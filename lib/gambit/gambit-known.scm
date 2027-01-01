;;; gambit-known.scm -- part of gambit-syntax.sld: the texts of JavaScript in Gerbil's library that we do ourselves. In WebAssembly a call of
;;; (##inline-host-expression "text" argument ...) or -statement, with one of these texts, is at expansion the call of the procedure beside it,
;;; which is in gambit-inline.scm. That procedure gets the text, too: for arguments that it does not take on itself, JavaScript runs the text as for
;;; any other. So the result and the error are those of JavaScript.
;;; A text is compared as a whole: when Gerbil's library changes it, it runs as JavaScript again, only slower.
(define-for-syntax known-texts
  '( ;; std/vector/u8vector.ss: floats and doubles in bytes, little-endian
    ("new @Flonum@(new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).getFloat32(@scm2host@(@2@), true))" . |%js:float-ref|)
    ("new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).setFloat32(@scm2host@(@2@), @scm2host@(@3@), true);" . |%js:float-set!|)
    ("new @Flonum@(new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).getFloat64(@scm2host@(@2@), true))" . |%js:double-ref|)
    ("new DataView(@1@.@elems@.buffer, @1@.@elems@.byteOffset).setFloat64(@scm2host@(@2@), @scm2host@(@3@), true);" . |%js:double-set!|)
    ;; std/text/markup/scan-input.ss: a step of the FNV hash
    ("@host2scm@(Math.imul(@scm2host@(@1@) ^ @scm2host@(@2@), 16777619) & 0x1fffffff)" . |%js:fnv|)
    ;; std/serde/util.ss: in JavaScript a symbol or keyword of any name is found here
    ("((table, name) => Object.hasOwn(table, name) ? table[name] : false)(@symbol_table@, @scm2host@(@1@))" . |%js:symbol|)
    ("((table, name) => Object.hasOwn(table, name) ? table[name] : false)(@keyword_table@, @scm2host@(@1@))" . |%js:keyword|)
    ;; std/js.ss: js-sync calls its bridge so
    ("@foreign2host@(@1@)(@2@)" . |%js:apply-foreign|)
    ;; std/crypto/evp.ss
    ("((a, b) => @host2scm@(a.length === b.length ? a.reduce((r, x, i) => r | x ^ b[i], 0) : 1))(@1@.@elems@, @2@.@elems@)" . |%js:memcmp|)
    ("@host2scm@(@1@ instanceof @Foreign@ && @foreign2host@(@1@)?.compress !== undefined)" . |%js:of-object|)
    ("@host2scm@(@1@ instanceof @Foreign@ && @foreign2host@(@1@)?.mode !== undefined)" . |%js:of-object|)
    ;; std/net/ssl/libssl.ss
    ("@host2scm@(@1@ instanceof @Foreign@ && @foreign2host@(@1@)?.[@scm2host@(@2@)] !== undefined)" . |%js:of-object|)
    ;; std/os/sockopt.ss: an int of 4 bytes
    ("@host2scm@(@1@.@elems@[0] | @1@.@elems@[1] << 8 | @1@.@elems@[2] << 16 | @1@.@elems@[3] << 24)" . |%js:int-ref|)))
