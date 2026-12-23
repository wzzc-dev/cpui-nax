/* Fortify shims for statically linked FreeType under the Nax internal
 * linker. The bundled libc.a has no *_chk fortified wrappers; forward to
 * plain libc. scripts/nax.sh compiles this into build/links/ft_shim.o.
 */
#include <setjmp.h>
#include <stdio.h>
#include <stdarg.h>
#include <string.h>

void __longjmp_chk(jmp_buf env, int val, void *func) { (void)func; _longjmp(env, val); }

int __snprintf_chk(char *s, size_t maxlen, int flag, size_t slen, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); (void)flag; (void)slen;
    int r = vsnprintf(s, maxlen, fmt, ap); va_end(ap); return r;
}

int __vsnprintf_chk(char *s, size_t maxlen, int flag, size_t slen, const char *fmt, va_list ap) {
    (void)flag; (void)slen; return vsnprintf(s, maxlen, fmt, ap);
}

char *__strcpy_chk(char *dest, const char *src, size_t destlen) { (void)destlen; return strcpy(dest, src); }
char *__strncpy_chk(char *dest, const char *src, size_t n, size_t destlen) { (void)destlen; return strncpy(dest, src, n); }
char *__strcat_chk(char *dest, const char *src, size_t destlen) { (void)destlen; return strcat(dest, src); }

void *__memcpy_chk(void *dest, const void *src, size_t n, size_t destlen) { (void)destlen; return memcpy(dest, src, n); }
void *__memmove_chk(void *dest, const void *src, size_t n, size_t destlen) { (void)destlen; return memmove(dest, src, n); }
void *__memset_chk(void *dest, int c, size_t n, size_t destlen) { (void)destlen; return memset(dest, c, n); }

int __fprintf_chk(FILE *fp, int flag, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); (void)flag;
    int r = vfprintf(fp, fmt, ap); va_end(ap); return r;
}

int __vfprintf_chk(FILE *fp, int flag, const char *fmt, va_list ap) {
    (void)flag; return vfprintf(fp, fmt, ap);
}

int __printf_chk(int flag, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); (void)flag;
    int r = vprintf(fmt, ap); va_end(ap); return r;
}

int __sprintf_chk(char *s, int flag, size_t slen, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); (void)flag; (void)slen;
    int r = vsprintf(s, fmt, ap); va_end(ap); return r;
}

int __vsprintf_chk(char *s, int flag, size_t slen, const char *fmt, va_list ap) {
    (void)flag; (void)slen; return vsprintf(s, fmt, ap);
}

FILE *fopen64(const char *path, const char *mode) { return fopen(path, mode); }
