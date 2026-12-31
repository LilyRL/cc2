int putchar(int c);

int put_char(int c) {
  putchar(c);
  return 0;
}

int put_digit(int d) {
  put_char(d + 48);
  return 0;
}

int put_newline(void) {
  put_char(10);
  return 0;
}

int print_uint(unsigned int n) {
  if (n >= 10) {
    print_uint(n / 10);
  }

  put_digit(n % 10);
  return 0;
}

int print_int(int n) {
  if (n < 0) {
    put_char(45);
    unsigned int magnitude = (unsigned int)(-(n + 1));
    print_uint(magnitude + 1);
  } else {
    print_uint((unsigned int)n);
  }

  return 0;
}

int print_ulong(unsigned long n) {
  if (n >= 10) {
    print_ulong(n / 10);
  }

  put_digit(n % 10);
  return 0;
}

int print_long(long n) {
  if (n < 0) {
    put_char(45);
    unsigned long magnitude = (unsigned long)(-(n + 1));
    print_ulong(magnitude + 1);
  } else {
    print_ulong((unsigned long)n);
  }

  return 0;
}

int print_double(double n) {
  if (n != n) {
    put_char(110);
    put_char(97);
    put_char(110);
    return 0;
  }

  if (n * 0.0 != 0.0) {
    if (n < 0) {
      put_char(45);
    }
    put_char(105);
    put_char(110);
    put_char(102);
    return 0;
  }

  if (n < 0) {
    put_char(45);
    n = -n;
  }

  if (n == 0.0) {
    put_char(48);
    put_char(46);
    put_char(48);
    put_char(101);
    put_char(48);
    return 0;
  }

  int exponent = 0;
  while (n >= 10.0) {
    n /= 10.0;
    exponent++;
  }
  while (n < 1.0) {
    n *= 10.0;
    exponent--;
  }

  int digit = (int)n;
  put_digit(digit);
  put_char(46);
  n -= digit;

  for (int i = 0; i < 6; i++) {
    n *= 10.0;
    digit = (int)n;
    put_digit(digit);
    n -= digit;
  }

  put_char(101);
  print_int(exponent);
  return 0;
}

int print_float(float n) { return print_double((double)n); }

int log_int(int n) {
  print_int(n);
  put_newline();
  return n;
}

int log_uint(unsigned int n) {
  print_uint(n);
  put_newline();
  return n;
}

int log_long(long n) {
  print_long(n);
  put_newline();
  return n;
}

int log_ulong(unsigned long n) {
  print_ulong(n);
  put_newline();
  return n;
}

int log_float(float n) {
  print_float(n);
  put_newline();
  return n;
}

int log_double(double n) {
  print_double(n);
  put_newline();
  return n;
}

int safe_int_denominator(int n) {
  if (n == 0 || n == -1) {
    return 1;
  } else {
    return n;
  }
}

unsigned int safe_uint_denominator(unsigned int n) {
  if (n == 0) {
    return 1;
  } else {
    return n;
  }
}

long safe_long_denominator(long n) {
  if (n == 0 || n == -1) {
    return 1;
  } else {
    return n;
  }
}

unsigned long safe_ulong_denominator(unsigned long n) {
  if (n == 0) {
    return 1;
  } else {
    return n;
  }
}

float safe_float_denominator(float n) {
  if (n == 0) {
    return 1;
  } else {
    return n;
  }
}

double safe_double_denominator(double n) {
  if (n == 0) {
    return 1;
  } else {
    return n;
  }
}
