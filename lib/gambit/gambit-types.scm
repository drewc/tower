;;; gambit-types.scm -- part of gambit.sld: the types of Gambit's own structures, as Gambit describes them (commit 05c6095 of 25 December 2026, which Gerbil 0.19 brings along; lib/_gambit#.scm, Marc Feeley and others):
;;; name, identity, name of the type, flags, supertype, fields with their flags; #f stands for all their initial values. Written by a program that asked Gambit for them, not by hand.
;;; The compiler of Gerbil copies names and places of the fields into what it writes (`defsystem-class-info' in its core/mop.ss). Our own ports, threads
;;; and so on do not have these fields; nothing that we run takes them apart.
(define-types
  (macro-type-port |##type-15-fe3e988a-c59d-47ce-8592-93b02ce12af1| port 31 #f #(mutex 1 #f rkind 1 #f wkind 1 #f name 1 #f wait 1 #f close 1 #f roptions 1 #f rtimeout
    1 #f rtimeout-thunk 1 #f set-rtimeout 1 #f woptions 1 #f wtimeout 1 #f wtimeout-thunk 1 #f set-wtimeout 1 #f io-exception-handler 1 #f))
  (macro-type-object-port |##type-19-a4ef4750-7ce6-4388-9d5f-48e04bf3ae4b| object-port 31 (macro-type-port) #(read-datum 1 #f write-datum 1 #f newline 1 #f force-output
    1 #f))
  (macro-type-character-port |##type-37-a7e0fe95-65e9-4b00-b080-b7e6b12d9c6f| character-port 31 (macro-type-object-port) #(rbuf 1 #f rlo 1 #f rhi 1 #f rchars 1 #f
    rlines 1 #f rcurline 1 #f rbuf-fill 1 #f peek-eof? 1 #f wbuf 1 #f wlo 1 #f whi 1 #f wchars 1 #f wlines 1 #f wcurline 1 #f wbuf-drain 1 #f input-readtable 1 #f
    output-readtable 1 #f output-width 1 #f))
  (macro-type-byte-port |##type-45-fe99424c-d1da-48f1-b613-9c735692790e| byte-port 31 (macro-type-character-port) #(rbuf 1 #f rlo 1 #f rhi 1 #f rbuf-fill 1 #f wbuf 1 #f
    wlo 1 #f whi 1 #f wbuf-drain 1 #f))
  (macro-type-device-port |##type-49-a1d146d0-78f6-437f-aa67-3b9b5bb333dc| device-port 31 (macro-type-byte-port) #(rdevice-condvar 1 #f wdevice-condvar 1 #f
    event-condvar 1 #f name 1 #f))
  (macro-type-address-info |##type-4-f165f359-8685-48da-bc99-f38827ad8af9| address-info 28 #f #(family 18 #f socket-type 18 #f protocol 18 #f socket-info 18 #f))
  (macro-type-condvar |##type-11-6bd864f0-27ec-4639-8044-cf7c0135d716| condition-variable 29 #f #(lock1 9 #f btq-deq-next 9 #f btq-deq-prev 9 #f btq-color 9 #f
    btq-parent 9 #f btq-left 9 #f btq-leftmost 9 #f btq-owner 9 #f lock2 9 #f name 17 #f specific 17 #f))
  (macro-type-directory-port |##type-21-f118f601-23ad-493f-9ef9-ac1dd259de18| directory-port 31 (macro-type-object-port) #(rdevice-condvar 1 #f path 1 #f))
  (macro-type-event-queue-port |##type-21-a4a724bb-335a-42dd-8027-5ffd9eaf943c| event-queue-port 31 (macro-type-object-port) #(rdevice-condvar 1 #f selector 1 #f))
  (macro-type-file-info |##type-13-41abc50f-928b-48b9-8d2b-77f53b260e71| file-info 29 #f #(type 18 #f device 18 #f inode 18 #f mode 18 #f number-of-links 18 #f owner 18
    #f group 18 #f size 18 #f last-access-time 18 #f last-modification-time 18 #f last-change-time 18 #f attributes 18 #f creation-time 18 #f))
  (macro-type-mutex |##type-11-42fe9aac-e9c6-4227-893e-a0ad76f58932| mutex 29 #f #(lock1 9 #f btq-deq-next 9 #f btq-deq-prev 9 #f btq-color 9 #f btq-parent 9 #f
    btq-left 9 #f btq-leftmost 9 #f btq-owner 9 #f lock2 9 #f name 17 #f specific 17 #f))
  (macro-type-processor |##type-21-A6899D11-290C-42A6-B47A-57C6B908698F| processor 29 #f #(lock1 1 #f condvar-deq-next 1 #f condvar-deq-prev 1 #f btq-color 1 #f
    btq-parent 1 #f btq-left 1 #f btq-leftmost 1 #f false 1 #f lock2 1 #f toq-color 1 #f toq-parent 1 #f toq-left 1 #f toq-leftmost 1 #f current-thread 1 #f
    unused-field15 1 #f floats 1 #f processor-deq-next 1 #f processor-deq-prev 1 #f id 1 #f interrupts-head 1 #f interrupts-tail 1 #f))
  (macro-type-raw-device-port |##type-20-E641E009-FCAA-412D-B283-587F5C6D4EC1| raw-device-port 31 (macro-type-port) #(rdevice-condvar 1 #f wdevice-condvar 1 #f type 1
    #f id 1 #f specific 1 #f))
  (macro-type-readenv |##type-10-A488CFB0-2CF4-4EEF-A8BE-930FC4CB4AB3| readenv 29 #f #(port 1 #f readtable 1 #f wrapper 1 #f unwrapper 1 #f script-line 1 #f
    case-conversion? 1 #f labels 1 #f container 1 #f filepos 1 #f read-cont 1 #f))
  (macro-type-readtable |##type-41-B1E5C9EE-B4F9-4D3C-AACD-FE12D696101F| readtable 29 #f #(case-conversion? 1 #f keywords-allowed? 1 #f escaped-char-table 1 #f
    named-char-table 1 #f sharp-bang-table 1 #f char-delimiter?-table 1 #f char-handler-table 1 #f char-sharp-handler-table 1 #f max-unescaped-char 1 #f
    escape-ctrl-chars? 1 #f sharing-allowed? 1 #f eval-allowed? 1 #f write-extended-read-macros? 1 #f write-cdr-read-macros? 1 #f max-write-level 1 #f max-write-length
    1 #f pretty-print-formats 1 #f quote-keyword 1 #f quasiquote-keyword 1 #f unquote-keyword 1 #f unquote-splicing-keyword 1 #f sharp-quote-keyword 1 #f
    sharp-quasiquote-keyword 1 #f sharp-unquote-keyword 1 #f sharp-unquote-splicing-keyword 1 #f sharp-num-keyword 1 #f sharp-seq-keyword 1 #f paren-handler 1 #f
    bracket-handler 1 #f brace-handler 1 #f angle-handler 1 #f start-syntax 1 #f six-type? 1 #f r6rs-compatible-read? 1 #f r6rs-compatible-write? 1 #f
    r7rs-compatible-read? 1 #f r7rs-compatible-write? 1 #f here-strings-allowed? 1 #f dot-at-head-of-list-allowed? 1 #f comment-handler 1 #f foreign-write-handler-table
    1 #f))
  (macro-type-socket-info |##type-3-837d9768-9d27-455e-ac65-5ae59f43f79e| socket-info 28 #f #(family 18 #f port-number 18 #f address 18 #f))
  (macro-type-string-port |##type-43-f5264d6c-cb90-4a74-8810-9ae0b1e1f08c| string-port 31 (macro-type-character-port) #(peer 1 #f fifo 1 #f rcondvar 1 #f wcondvar 1 #f
    width 1 #f capacity 1 #f))
  (macro-type-table |##type-6-F3F63A41-2974-4D41-8B24-1744E866741D| table 29 #f #(flags 1 #f test 1 #f hash 1 #f loads 1 #f gcht 1 #f init 1 #f))
  (macro-type-tcp-server-port |##type-21-e7f8dac4-0e85-4605-a8bd-6bd6b5262d4c| tcp-server-port 31 (macro-type-object-port) #(rdevice-condvar 1 #f client-psettings 1
    #f))
  (macro-type-tgroup |##type-15-713f0ba8-1d76-4a68-8dfa-eaebd4aef1e3| thread-group 29 #f #(tgroups-deq-next 17 #f tgroups-deq-prev 17 #f tgroups 17 #f parent 17 #f name
    17 #f suspend-condvar 17 #f specific 17 #f unused1 17 #f unused2 17 #f unused3 17 #f unused4 17 #f unused5 17 #f unused6 17 #f threads-deq-next 17 #f
    threads-deq-prev 17 #f))
  (macro-type-thread |##type-34-d05e0aa7-e235-441d-aa41-c1ac02065460| thread 31 #f #(lock1 9 #f btq-deq-next 9 #f btq-deq-prev 9 #f btq-color 9 #f btq-parent 9 #f
    btq-left 9 #f btq-leftmost 9 #f tgroup 9 #f lock2 9 #f toq-color 9 #f toq-parent 9 #f toq-left 9 #f toq-leftmost 9 #f threads-deq-next 9 #f threads-deq-prev 9 #f
    floats 9 #f btq-container 9 #f toq-container 9 #f name 9 #f end-condvar 9 #f exception? 9 #f result 9 #f cont 9 #f denv 9 #f denv-cache1 9 #f denv-cache2 9 #f
    denv-cache3 9 #f repl-channel 9 #f mailbox 9 #f specific 9 #f resume-thunk 9 #f interrupts-head 9 #f interrupts-tail 9 #f last-processor 9 #f))
  (macro-type-time |##type-4-9700b02a-724f-4888-8da8-9b0501836d8e| time 29 #f #(point 1 #f type 1 #f second 1 #f nanosecond 1 #f))
  (macro-type-u8vector-port |##type-51-fd0b10bf-219c-4cde-be79-d959cec702a5| u8vector-port 31 (macro-type-byte-port) #(peer 1 #f fifo 1 #f rcondvar 1 #f wcondvar 1 #f
    width 1 #f capacity 1 #f))
  (macro-type-udp-port |##type-22-AB62859B-18EF-47D3-8AC5-69D3103EDE6F| udp-port 31 (macro-type-object-port) #(rdevice-condvar 1 #f wdevice-condvar 1 #f latest-source 1
    #f))
  (macro-type-vector-port |##type-32-bf2fa024-cc0a-419a-bcbf-cff3c2385050| vector-port 31 (macro-type-object-port) #(rbuf 1 #f rlo 1 #f rhi 1 #f rbuf-fill 1 #f wbuf 1
    #f wlo 1 #f whi 1 #f wbuf-drain 1 #f peer 1 #f fifo 1 #f rcondvar 1 #f wcondvar 1 #f capacity 1 #f))
  (macro-type-vm |##type-19-F86D8C06-0129-4798-B170-49E593E6A7FD| vm 29 #f #(lock1 1 #f unused-field2 1 #f unused-field3 1 #f unused-field4 1 #f unused-field5 1 #f
    unused-field6 1 #f unused-field7 1 #f unused-field8 1 #f lock2 1 #f unused-field10 1 #f unused-field11 1 #f unused-field12 1 #f unused-field13 1 #f unused-field14 1
    #f unused-field15 1 #f unused-field16 1 #f processor-deq-next 1 #f processor-deq-prev 1 #f idle-processor-count 1 #f))
  (macro-type-writeenv |##type-11-f5cfcf78-bba4-4140-9aa0-1a136c50d36b| writeenv 29 #f #(style 1 #f port 1 #f readtable 1 #f marktable 1 #f force? 1 #f width 1 #f shift
    1 #f close-parens 1 #f level 1 #f limit 1 #f max-unescaped-char 1 #f)))
