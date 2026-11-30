; Run with z3 proofs/monitor.smt2. Each query seeks a counterexample.
; These are hand-translated transitions. XCTest exercises the Swift implementations.

; AppInstance.precedes: normalize a missing date to distantPast, then compare
; finite dates and PIDs lexicographically. Real numbers model the already
; rounded timestamp values. A live process has a unique PID.
(define-fun older ((a Real) (p Int) (b Real) (q Int)) Bool
  (ite (= a b) (< p q) (< a b)))
(declare-const a Real)
(declare-const b Real)
(declare-const c Real)
(declare-const p Int)
(declare-const q Int)
(declare-const r Int)
(echo "Launch order: irreflexive, transitive, total on distinct live PIDs")
(push)
(assert (or (older a p a p)
            (and (older a p b q) (older b q c r) (not (older a p c r)))
            (and (distinct p q) (= (older a p b q) (older b q a p)))))
(check-sat)
(pop)

; applyNetworkSample: model both UInt64 counter lanes before Double conversion.
; The first reading and each route switch initialize both baselines to the
; first counters. A missing read leaves both baselines and last readings alone.
; The inductive step below covers every pair of consecutive successful reads.
(declare-const baseRx (_ BitVec 64))
(declare-const baseTx (_ BitVec 64))
(declare-const oldRx (_ BitVec 64))
(declare-const oldTx (_ BitVec 64))
(declare-const rx (_ BitVec 64))
(declare-const tx (_ BitVec 64))
(define-fun reset () Bool (or (bvult rx oldRx) (bvult tx oldTx)))
(define-fun nextRx () (_ BitVec 64) (ite reset rx baseRx))
(define-fun nextTx () (_ BitVec 64) (ite reset tx baseTx))
(echo "Session: baseline bounded, both totals reset together, otherwise nondecreasing")
(push)
(assert (and (bvule baseRx oldRx) (bvule baseTx oldTx)))
(assert (or (bvugt nextRx rx) (bvugt nextTx tx)
            (and reset (or (distinct rx nextRx) (distinct tx nextTx)))
            (and (not reset)
                 (or (bvult (bvsub rx nextRx) (bvsub oldRx baseRx))
                     (bvult (bvsub tx nextTx) (bvsub oldTx baseTx))))))
(check-sat)
(pop)

; StatMonitor.append and InsightEngine.log add one and trim excess entries.
(echo "History and event buffers: capacity preserved by each insertion")
(declare-const size Int)
(declare-const capacity Int)
(define-fun added () Int (+ size 1))
(define-fun trimmed () Int (ite (> added capacity) (- added (- added capacity)) added))
(push)
(assert (and (>= size 0) (<= size capacity) (> capacity 0)))
(assert (or (<= trimmed 0) (> trimmed capacity)
            (and (< size capacity) (distinct trimmed (+ size 1)))))
(check-sat)
(pop)

; sampleDetail, completeDetail and setPaused run on the main actor. Count
; outstanding readers until their completion is consumed. An invalidated
; completion can request a retry only after it frees its slot. Model that
; retry as the next 'request' transition. The empty initial state satisfies
; readers == 0 and occupied == false.
(declare-datatypes () ((Action request pause resume finish)))
(declare-const action Action)
(declare-const paused Bool)
(declare-const occupied Bool)
(declare-const readers Int)
(define-fun start () Bool (and (= action request) (not paused) (not occupied)))
(define-fun returned () Bool (and (= action finish) occupied))
(define-fun nextReaders () Int (+ readers (ite start 1 0) (ite returned (- 1) 0)))
(define-fun nextOccupied () Bool (or start (and occupied (not returned))))
(echo "Detail reader: at most one occupied slot across requests and pause/resume")
(push)
(assert (= readers (ite occupied 1 0)))
(assert (or (< nextReaders 0) (> nextReaders 1)
            (distinct nextReaders (ite nextOccupied 1 0))
            (and occupied (or (= action pause) (= action resume)) (not nextOccupied))))
(check-sat)
(pop)

; CPUReader: all four Mach state counters are UInt32. Busy and total are
; modulo sums. The interval contains fewer than 2^32 ticks on a single core.
(declare-const busy (_ BitVec 32))
(declare-const idle (_ BitVec 32))
(declare-const work (_ BitVec 32))
(declare-const rest (_ BitVec 32))
(define-fun busyDelta () (_ BitVec 32) (bvsub (bvadd busy work) busy))
(define-fun totalDelta () (_ BitVec 32)
  (bvsub (bvadd (bvadd busy work) (bvadd idle rest)) (bvadd busy idle)))
(echo "CPU: individual wraps preserve deltas and busy never exceeds total")
(push)
(assert (bvuge (bvadd work rest) work))
(assert (or (distinct busyDelta work) (distinct totalDelta (bvadd work rest))
            (bvugt busyDelta totalDelta)))
(check-sat)
(pop)
