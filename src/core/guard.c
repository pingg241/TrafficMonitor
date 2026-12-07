/* Runs a callback under a structured exception handler, so that an access
 * violation or C++ exception thrown inside a plugin DLL is returned as an
 * exception code instead of terminating the process. Zig has no __try, so
 * this one function is C (built with -fms-extensions). */

typedef void (*tm_thunk)(void *ctx);
unsigned long _exception_code(void);

unsigned long tm_guarded_call(tm_thunk fn, void *ctx)
{
    unsigned long code = 0;
    __try {
        fn(ctx);
    } __except (code = _exception_code(), 1) {
        return code ? code : 1;
    }
    return 0;
}
