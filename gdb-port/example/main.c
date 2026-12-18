void __main(void) { }                      /* GCC's constructor hook, called from main */
int counter;
static int add(int a, int b) { int t = a + b; counter = t; return t; }
int main(void) { int i, s = 0; for (i = 0; i < 5; i++) s = add(s, i); for (;;) ; }
