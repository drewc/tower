;; cpart.scm: a module of c.scm. Its static `helper' and its macro are its own.
(c-declare "#include <stdlib.h>")
(c-declare "static int helper(int x) { return x + 100; }")
(c-declare "static int same_one(void)\n{ return 7; }")
(define two (c-lambda (int) int "___return(helper(___arg1));"))
(define same2 (c-lambda () int "same_one"))
(define times2 (c-lambda (int) int "___return(2 * ___arg1);"))
;; As std/ffi of Gerbil: the same guarded function in every module, which releases what it hands out.
(c-declare "#ifndef ___GERBIL_FFI_MACROLOGY\n#define ___GERBIL_FFI_MACROLOGY\nstatic ___SCMOBJ ffi_free (void *ptr)\n{\n free (ptr);\n return ___FIX (___NO_ERR);\n}\n#endif\n")
(c-define-type cell2 "long")
(c-define-type cell2* (pointer cell2 (cell2*) "ffi_free"))
(define new-cell2 (c-lambda () cell2* "___return(malloc(8));"))
(c-declare "#ifndef TWICE_H\n#define TWICE_H\nstatic int twice(int x) { return 2 * x; }\n#endif\n")
(define (part-twice x) ((c-lambda (int) int "___return(twice(___arg1));") x))
