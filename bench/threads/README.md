# What threads cost, and whom they serve

    python3 bench/threads/run.py                    # all, under a minute for each system
    python3 bench/threads/run.py -s tower,gambit -m wake,equal -n 5

    python3 bench/threads/run.py -s tower,tower-18,old=../old -c 1,16   # on so many processors; and another copy of Tower

The same programs for Tower, Gambit and Go; `tower-18` is Tower with the procedures of SRFI 18, as Gambit has them. `body.scm` is for both Schemes, which differ only in the names in `tower.scm` and
`gambit.scm`; `go.go` does the same in Go's terms. A system that is not installed is left out. For costs there is the time of all processors together, too: what those cost that look for something to do. The least of several runs counts, for the
others the median.

| | what is measured |
|---|---|
| create | start a thread and wait for its end |
| many, million | start 10^5 or 10^6 threads, then wait for the end of each |
| running | wait for a thread that still runs |
| yield, herd, throng, deep | give way: 2 threads; 1000; 10^5; two with deep stacks |
| mutex, contended, hand-over | lock and unlock: alone; with others; the owner yields while others wait |
| crowded, broadcast | 1000 threads want one mutex; 1000 wait for one condition |
| ping-pong | two threads answer each other: by a condition variable, by messages |
| ring | a number goes around 1000 threads |
| mail, flood | mailboxes: there and back; 10^6 messages for one thread |
| limits, naps | the same with time limits that are not reached, or are 0; `(sleep 0)` |
| consumers | several producers and consumers of one channel |
| sleepers | 100000 threads that sleep, all for another time: how late, and what it costs |
| memory | bytes for each thread that waits |
| speed, fork | the same work on more cores: large pieces; a thread for each call |
| wake | **latency**: a thread sleeps for 1 ms, again and again, while two threads for each core compute: how late is it? |
| answer | the same for a thread that answers questions |
| equal | **fairness**: threads that compute, more than cores: the least and the most that one of them gets, in percent of the mean |
| mixed | the share of threads that compute, beside others that only yield |
| crowd | 3000 threads that yield: the least and the most turns, in percent of the mean |

Latency, fairness and speed-up mean something only on a machine that has nothing else to do: `run.py` prints the load before and after.
