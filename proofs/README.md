# Monitor regression and invariant coverage

The baseline for this audit is `5fb5eee`. Run `z3 proofs/monitor.smt2` from the repository root. Each of the five queries asks for a violating input and should return `unsat`. Run `./scripts/check-macos.sh test` and `./scripts/check-macos.sh release-test` for the Swift implementation.

## Proof assumptions

| Model | Guarantee and boundary |
| --- | --- |
| Launch order | Finite, mutually visible processes with distinct PIDs and consistent, finite launch dates have one oldest candidate. The model verifies the strict ordering from which uniqueness follows. OS visibility and the updater's eventual exit are external assumptions. |
| Session traffic | Between observed resets, subtracting the session baseline cannot underflow and the integer totals never decrease. Either counter falling resets both baselines. Multiple resets between successful reads can go undetected when the next value exceeds the previous one. The UI converts totals to Double, which rounds large integers. |
| History and event buffers | Starting empty, insertion and trimming preserve the capacity bound. Age-based removal can only reduce the count. The Swift properties separately exercise expiry and event identity. |
| Detail reads | Serial main-actor transitions preserve the one-reader bound while an OS read is blocked, including across pause and resume. Completion is consumed once. There is no bound on OS completion time. |
| CPU ticks | Adding and subtracting the kernel's UInt32 counters modulo 2³² preserves both deltas when a core accumulates fewer than 2³² ticks during the sampling interval. |

These models are hand-translated from Swift. Changes to a transition require checking both its model and its executable tests.

## Historical fixes

| Commits | Properties exercised | Integration boundary |
| --- | --- | --- |
| `8f355b8`, `c962e84` | Shared WebKit attribution, nested bundle grouping, conservation of CPU and saturating memory totals | Visibility of live processes depends on OS permissions. |
| `97df10f`, `75e3d8c` | Counter rollback, missing reads, wake resets and bounded history. Existing suspended-reader tests exercise cancellation and single-flight dispatch. | Wall-clock wakeups, sleep notifications and scheduling are machine-dependent. |
| `37c8c49` | Disk capacity thresholds, unknown VPN traces, SMC float classes, thermal transitions, battery hysteresis, grace periods and unique event IDs | Intel core discovery, live SMC data and OS mount metadata depend on hardware. The later single-flight fix supersedes the original timeout behavior. |
| `97a289d`, `31f08f4`, `a5d8efe`, `7333781`, `e6e0d41` | Existing tests cover menu presentation equality, formatting, timer tolerance and fan polling. | WindowServer redraw counts, native controls, spacing and palette need runtime or visual inspection. |
| `d8dd03c`, `2b5e2a8`, `f05038c`, `905729b` | Launch ordering, diagnostic flags and Launch at Login installation paths | OS process enumeration, remounting a new filesystem at the same path, and signed updater handoff need integration coverage. |
| `b6e24fa`, `42c6f7d` | Numeric zero, process baseline behavior, snapshot dimensions and sRGB conversion over source depths and color spaces | Keyboard focus and native popover behavior require a window session. |
| `4e2ed11`, `b6b224e` | Event expiry, muted-alert selection, cooldown and session totals across missed samples and asymmetric counter resets | Notification Center delivery and accessibility behavior require system integration. |

## Counterexamples corrected

- On a single route, byte readings of 100, 500 and 200 produced a session total of 100 after the reset. Comparing each successful read to the previous successful read detects this drop even when an intervening sample failed.
- An unplugged battery moving from 20% to 22% kept its low-battery alert active.
- A PID reused by a new process could inherit the previous occupant's CPU baseline when its tick count was larger.
- Two process rows with finite CPU values of 1e308 produced an infinite group total.
- When an individual 32-bit Mach CPU counter wrapped, 64-bit subtraction of the aggregate totals could report a nearly 100% busy core for a partly idle interval.
- A reachability callback queued before sleep could run after wake and publish an old path state. Publication now checks the originating monitor's identity.
