(declare (block) (standard-bindings) (extended-bindings))
(begin
  (define std/js#js-key
    (lambda (_%key2758%_)
      (if (string? _%key2758%_)
          _%key2758%_
          (if (symbol? _%key2758%_)
              (##symbol->string _%key2758%_)
              (if (keyword? _%key2758%_)
                  (##keyword->string _%key2758%_)
                  (if (fixnum? _%key2758%_)
                      _%key2758%_
                      (let ()
                        (declare (not safe))
                        (error '"Bad property name" _%key2758%_))))))))
  (define std/js#js-eval-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(async (code) => (1, eval)(code))"))
  (define std/js#js-eval
    (lambda (_%code2756%_)
      ((##host-function-memoized std/js#js-eval-descr) _%code2756%_)))
  (define std/js#js-function
    (lambda (_%descr2754%_)
      (if (string? (unbox _%descr2754%_))
          (set-box! _%descr2754%_ (std/js#js-eval (unbox _%descr2754%_)))
          '#!void)
      (unbox _%descr2754%_)))
  (define std/js#import-js-value
    (lambda (_%descr2748%_ _%path2749%_)
      (let ((_%$e2751%_ ((std/js#js-function _%descr2748%_))))
        (if _%$e2751%_
            _%$e2751%_
            (let ()
              (declare (not safe))
              (error '"import-js needs gerbil-loader, which adds the import to the module"
                     _%path2749%_))))))
  (define std/js#js-object*
    (lambda (_%pairs2744%_)
      ((std/js#js-function std/js#object-descr)
       (map (lambda (_%pair2746%_)
              (list (std/js#js-key (car _%pair2746%_)) (cdr _%pair2746%_)))
            _%pairs2744%_))))
  (define std/js#object-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(pairs) => Object.fromEntries(pairs)"))
  (define std/js#js-get1
    (lambda (_%object2741%_ _%key2742%_)
      (##inline-host-expression
       '"((x) => typeof x === 'function' ? @host2foreign@(x) : @host2scm@(x))(@scm2host@(@1@)[@scm2host@(@2@)])"
       _%object2741%_
       _%key2742%_)))
  (define std/js#js-get
    (lambda (_%object2733%_ . _%keys2734%_)
      (let _%loop2736%_ ((_%object2738%_ _%object2733%_)
                         (_%keys2739%_ _%keys2734%_))
        (if (null? _%keys2739%_)
            _%object2738%_
            (let ((__tmp3336
                   (std/js#js-get1
                    _%object2738%_
                    (std/js#js-key (car _%keys2739%_))))
                  (__tmp3335 (cdr _%keys2739%_)))
              (declare (not safe))
              (_%loop2736%_ __tmp3336 __tmp3335))))))
  (define std/js#js-put!
    (lambda (_%object2729%_ _%key2730%_ _%value2731%_)
      ((std/js#js-function std/js#put-descr)
       _%object2729%_
       (std/js#js-key _%key2730%_)
       _%value2731%_)
      '#!void))
  (define std/js#put-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(object, key, value) => { object[key] = value; }"))
  (define std/js#js-call
    (lambda (_%object2725%_ _%method2726%_ . _%args2727%_)
      (apply (std/js#js-function std/js#call-descr)
             _%object2725%_
             (std/js#js-key _%method2726%_)
             _%args2727%_)))
  (define std/js#call-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(object, method, ...args) => object[method](...args)"))
  (define std/js#js-apply
    (lambda (_%function2722%_ . _%args2723%_)
      (apply (std/js#js-function std/js#apply-descr)
             _%function2722%_
             _%args2723%_)))
  (define std/js#apply-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(f, ...args) => f(...args)"))
  (define std/js#js-new
    (lambda (_%constructor2714%_ . _%args2715%_)
      (if (procedure? _%constructor2714%_)
          (let ()
            (declare (not safe))
            (error '"js-new takes a function of JavaScript, from js-get or js-global, or a name"
                   _%constructor2714%_))
          '#!void)
      (let ((_%constructor2720%_
             (if (or (string? _%constructor2714%_)
                     (symbol? _%constructor2714%_))
                 (std/js#js-global _%constructor2714%_)
                 _%constructor2714%_)))
        (apply (std/js#js-function std/js#new-descr)
               _%constructor2720%_
               _%args2715%_))))
  (define std/js#new-descr
    (##inline-host-expression
     '"/*host-function*/@1@"
     '#&"(constructor, ...args) => new constructor(...args)"))
  (define std/js#js-global
    (lambda (_%name2712%_)
      (##inline-host-expression
       '"((x) => typeof x === 'function' ? @host2foreign@(x) : @host2scm@(x))(globalThis[@scm2host@(@1@)])"
       (std/js#js-key _%name2712%_))))
  (define std/js#js-sync-boundary (lambda () '#f))
  (define std/js#js-sync-thread (make-thread void 'js-sync))
  (define std/js#js-exception-message
    (lambda (_%e2678%_)
      (let* ((_%handler2692%_
              (lambda (_%_2686%_)
                '"an exception that display-exception can't show"))
             (_%thunk2704%_
              (lambda ()
                (call-with-output-string
                 (lambda (_%port2696%_)
                   (if (let () (declare (not safe)) (error-object? _%e2678%_))
                       (begin
                         (display (let ()
                                    (declare (not safe))
                                    (error-message _%e2678%_))
                                  _%port2696%_)
                         (for-each
                          (lambda (_%x2698%_)
                            (write-char '#\space _%port2696%_)
                            (write _%x2698%_ _%port2696%_))
                          (let ((_%$e2700%_
                                 (let ()
                                   (declare (not safe))
                                   (error-irritants _%e2678%_))))
                            (if _%$e2700%_ _%$e2700%_ '()))))
                       (let ((__tmp3337
                              (lambda ()
                                (let ()
                                  (declare (not safe))
                                  (display-exception__%
                                   _%e2678%_
                                   _%port2696%_)))))
                         (declare (not safe))
                         (call-with-parameters__1
                          __tmp3337
                          dump-stack-trace?
                          '#f))))))))
        (declare (not safe))
        (__with-catch _%handler2692%_ _%thunk2704%_))))
  (define std/js#js-exception
    (lambda (_%e2676%_)
      (if (##foreign? _%e2676%_)
          _%e2676%_
          (##inline-host-expression
           '"@host2foreign@(Object.defineProperty(\n  new Error(@scm2host@(@1@).trim()),\n  'scheme', { value: @scm2host@(@2@), writable: true, configurable: true }))"
           (std/js#js-exception-message _%e2676%_)
           _%e2676%_))))
  (define std/js#js-sync-fail
    (lambda (_%e2667%_)
      (let ((_%exception2669%_ (std/js#js-exception _%e2667%_))
            (_%src2670%_
             (##inline-host-expression
              '"@current_processor@.@slots@[14].@slots@[24][1]"))
            (_%dst2671%_
             (##inline-host-expression '"RTS.names.jsSync.dynwind")))
        (letrec ((_%abort2673%_
                  (lambda ()
                    (##inline-host-statement
                     '"throw @foreign2host@(@1@);"
                     _%exception2669%_))))
          (if (eq? _%src2670%_ _%dst2671%_)
              (let () (declare (not safe)) (_%abort2673%_))
              (##continuation-unwind-wind
               _%src2670%_
               _%dst2671%_
               _%abort2673%_))))))
  (define std/js#js-async-call
    (lambda (_%proc2641%_ . _%args2642%_)
      (let* ((_%handler2656%_
              (lambda (_%e2650%_)
                (##inline-host-expression
                 '"@host2foreign@(new RTS.names.jsSync.Raised(@foreign2host@(@1@)))"
                 (std/js#js-exception _%e2650%_))))
             (_%thunk2660%_ (lambda () (apply _%proc2641%_ _%args2642%_))))
        (declare (not safe))
        (__with-catch _%handler2656%_ _%thunk2660%_))))
  (define std/js#js-sync-refuse
    (lambda _%args2639%_
      (let ()
        (declare (not safe))
        (error '"would block in a synchronous call"))))
  (define std/js#js-sync-bridge
    (##inline-host-expression
     '"(function (idle, boundary, refuse, fail, handlerParameter, asyncCall) {\n  // one state per runtime, even if this module is loaded more than once\n  var names = RTS.names;\n  var state = names.jsSync ||\n      (names.jsSync = { depth: 0, guard: false, installed: false, dynwind: null });\n  // the box of an exception for a promise, see js-async-call\n  var Raised = state.Raised ||\n      (state.Raised = function Raised(value) { this.value = value; });\n  function settable(name) {\n    var descriptor = Object.getOwnPropertyDescriptor(names, name);\n    return descriptor !== undefined && descriptor.set !== undefined;\n  }\n  if (!state.installed) {\n    state.installed = true;\n    state.guard = ['_thread_save1', '_thread_save2', '_thread_save3', '_thread_save4',\n                   '_heartbeat_time'].every(settable);\n    if (state.guard) install();\n    if (settable('_os_condvar_select_resume')) deferResume();\n    if (['_function2scm', '_procedure2host'].every(settable)) unwrapFunctions();\n    if (settable('_async_call')) rejectWithRaised();\n  }\n  function refuseInSync(n) {\n    var name = '_thread_save' + n, save = names[name];\n    names[name] = function () {\n      if (state.depth > 0) { @nargs@ = n; return refuse; }\n      return save();\n    };\n  }\n  function install() {\n    var reschedule = names._thread_save1;\n    names._thread_save1 = function () {\n      if (state.depth > 0) { @r1@ = void 0; return @r0@; }\n      return reschedule();\n    };\n    refuseInSync(2);\n    refuseInSync(3);\n    refuseInSync(4);\n  }\n  // JavaScript that calls a procedure during a synchronous call, as forEach does with\n  // a procedure for its callback, queues the call, and that wakes the idle scheduler,\n  // which would run Gerbil's threads at once, on the stack of the synchronous call.\n  // The scheduler resumes when JavaScript is back in its event loop instead.\n  function deferResume() {\n    var resume = names._os_condvar_select_resume;\n    names._os_condvar_select_resume = function () {\n      if (state.depth > 0) setTimeout(names._os_condvar_select_resume, 0);\n      else resume();\n    };\n  }\n  // A function of JavaScript that became a procedure goes back to JavaScript as itself,\n  // and not as a new function that calls it in a thread and returns a promise, which a\n  // synchronous call can't wait for.\n  function unwrapFunctions() {\n    var function2scm = names._function2scm, procedure2host = names._procedure2host;\n    names._function2scm = function (fn) {\n      var proc = function2scm(fn);\n      proc.hostFunction = fn;\n      return proc;\n    };\n    names._procedure2host = function (proc) {\n      var fn = proc.hostFunction;\n      return fn !== undefined ? fn : procedure2host(proc);\n    };\n  }\n  // A call from JavaScript that waits for the result, as a procedure that became a function\n  // makes, runs the procedure in asyncCall, and its promise rejects with what JavaScript\n  // gets for an exception, such as the Error of JavaScript that it raised, and not with an\n  // Error of its text.\n  function settle(result) {\n    if (result instanceof Raised) throw result.value;\n    return result;\n  }\n  function rejectWithRaised() {\n    var asyncCallHost = names._async_call;\n    names._async_call = function (needResult, thread, proc, args) {\n      if (!needResult) return asyncCallHost(needResult, thread, proc, args);\n      args.unshift(proc);\n      return asyncCallHost(needResult, thread, asyncCall, args).then(settle);\n    };\n  }\n  // names is large and slow, so the heartbeat is set through its accessors\n  var heartbeatAccessor = Object.getOwnPropertyDescriptor(names, '_heartbeat_time');\n  var getHeartbeat = state.guard ? heartbeatAccessor.get : function () { return Infinity; };\n  var setHeartbeat = state.guard ? heartbeatAccessor.set : null;\n  var denvCache = null, boundCache = null;\n  var returned = false, value = void 0;\n  function syncReturn() {\n    returned = true;\n    value = @r1@;\n    return null; // leaves the trampoline\n  }\n  syncReturn.@id@ = 0;\n  syncReturn.@parent@ = boundary; // null breaks ##subprocedure-info\n  syncReturn.@fs@ = 2;\n  syncReturn.@link@ = 2;\n  return @host2foreign@(function (proc) {\n    return @host2foreign@(function (a, b, c) {\n      var n = arguments.length;\n      var r0 = @r0@, r1 = @r1@, r2 = @r2@, r3 = @r3@, r4 = @r4@, nargs = @nargs@,\n          stack = @stack@, sp = @sp@, pollcount = @pollcount@, returncount = @returncount@,\n          heartbeat = getHeartbeat(),\n          dynwind = state.dynwind;\n      var processor = @current_processor@, current = processor.@slots@[14];\n      var thread = current.@slots@[24] === false ? idle : current, slots = thread.@slots@;\n      var denv = slots[24], cache1 = slots[25], cache2 = slots[26], cache3 = slots[27];\n      // the dynamic environment of the call has fail as its exception handler\n      var bound = boundCache;\n      if (denvCache !== denv || bound[4].@cdr@ !== fail) {\n        bound = denv.slice();\n        bound[4] = new @Pair@(handlerParameter, fail);\n        denvCache = denv; boundCache = bound;\n      }\n      state.depth++;\n      state.dynwind = denv[1];\n      returned = false;\n      try {\n        processor.@slots@[14] = thread;\n        slots[24] = bound;\n        if (heartbeat !== Infinity) setHeartbeat(Infinity);\n        @pollcount@ = 0x3fffffff;\n        @stack@ = [void 0, null, @underflow@];\n        @sp@ = 2;\n        if (n > 3) {\n          var args = new Array(n);\n          for (var i = 0; i < n; i++) args[i] = @host2scm@(arguments[i]);\n          @call_start@(proc, args, syncReturn);\n        } else {\n          if (n > 0) @r1@ = @host2scm@(a);\n          if (n > 1) @r2@ = @host2scm@(b);\n          if (n > 2) @r3@ = @host2scm@(c);\n          @nargs@ = n;\n          @r0@ = syncReturn;\n          @trampoline@(proc);\n        }\n      } finally {\n        state.depth--;\n        state.dynwind = dynwind;\n        @r0@ = r0; @r1@ = r1; @r2@ = r2; @r3@ = r3; @r4@ = r4; @nargs@ = nargs;\n        @stack@ = stack; @sp@ = sp; @pollcount@ = pollcount; @returncount@ = returncount;\n        if (heartbeat !== Infinity) setHeartbeat(heartbeat);\n        processor.@slots@[14] = current;\n        slots[24] = denv; slots[25] = cache1; slots[26] = cache2; slots[27] = cache3;\n      }\n      if (!returned) throw new Error('escaped from a synchronous call');\n      returned = false;\n      var result = value;\n      value = void 0;\n      return typeof result === 'number' || typeof result === 'boolean'\n        ? result : @scm2host@(result);\n    });\n  });\n})(@1@, @2@, @3@, @4@, @5@, @6@)"
     std/js#js-sync-thread
     std/js#js-sync-boundary
     std/js#js-sync-refuse
     std/js#js-sync-fail
     ##current-exception-handler
     std/js#js-async-call))
  (define std/js#js-sync
    (lambda (_%proc2637%_)
      (##inline-host-expression
       '"@foreign2host@(@1@)(@2@)"
       std/js#js-sync-bridge
       _%proc2637%_))))
