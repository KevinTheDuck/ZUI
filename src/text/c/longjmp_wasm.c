/* What clang's setjmp and longjmp for WebAssembly call (-wasm-enable-sjlj). Zig's C library has it
   only for programs built with exceptions throughout. */
#include <stdint.h>

/* Lies in a jmp_buf. */
struct jump {
  void *call; /* the call of the function that ran setjmp */
  uint32_t label;
  struct { void *env; int value; } thrown;
};

__asm__(".globl __c_longjmp\n"
        ".tagtype __c_longjmp i32\n"
        "__c_longjmp:\n");

void __wasm_setjmp(void *env, uint32_t label, void *call) {
  struct jump *j = env;
  j->call = call;
  j->label = label;
}

/* The setjmp of this call that env is from; 0 when it is another call's. */
uint32_t __wasm_setjmp_test(void *env, void *call) {
  struct jump *j = env;
  return j->call == call ? j->label : 0;
}

_Noreturn void __wasm_longjmp(void *env, int value) {
  struct jump *j = env;
  j->thrown.env = env;
  j->thrown.value = value ? value : 1;
  __builtin_wasm_throw(1, &j->thrown); /* 1 is __c_longjmp */
}
