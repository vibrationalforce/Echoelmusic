# How well can a guest locate the host's beat?

In a joined session, **Jam → Check Link Timing → Clock uncertainty** gives the full width of the possible host-minus-guest clock offset at the instant of the check. It uses up to 32 matched replies and waits for four. The value is rounded upwards to whole milliseconds. Clock rate, network timing, audio output and a player's own response time are separate parts of the journey from one instrument to another.

## Two performances, one timestamp record

Suppose a guest sends at 0 ms and hears back at 100 ms. The host timestamps both receiving and replying at 10 ms. With a constant clock offset and nonnegative path delays, the host could be anywhere between 90 ms behind and 10 ms ahead. The usual four-timestamp midpoint is −40 ms. Both of these sessions produce exactly that record, even on repeated pings.

| Host minus guest | Guest → host | Host → guest |
| ---: | ---: | ---: |
| 0 ms | 10 ms | 90 ms |
| −80 ms | 90 ms | 10 ms |

A steady round trip can coexist with a 40 ms error in the midpoint in either direction. A scheduled downbeat lets packets arrive in advance. A spontaneous reply still travels between the musicians. The time taken for a speaker to produce sound requires a separate measurement.

## The drift assumption and the interval

Let guest time be $x$ and host time $H(x)=x+f(x)$. Assume $|f(x)-f(y)|\leq \rho |x-y|$ with $\rho=0.0001$, or 0.1 ms per second of **relative** drift. A hardware test would be needed to establish that drift limit for a particular device. The strictly increasing mapping and ordered local timestamps place each accepted exchange in causal order.

For exchange $i$, the guest sends at $s_i$ and receives at $r_i$. The corresponding host stamps are arrival $a_i$ and reply $b_i$. Causality requires $f(s_i)\leq U_i=a_i-s_i$ and $f(r_i)\geq L_i=b_i-r_i$. The entire history is feasible exactly when every pair satisfies $L_i\leq U_j+\rho|r_i-s_j|$. Subject to that test, the possible offset at the inspection time $t$ fills the interval

$$
\left[\max_i \big(L_i-\rho|t-r_i|\big),\;\min_j \big(U_j+\rho|t-s_j|\big)\right].
$$

To see attainability, add any proposed value in this interval as both a lower and an upper observation at $t$. All pairwise inequalities still hold. The maximum of the lower observations minus their distance penalties is a Lipschitz function that reaches the new observation and lies below every upper constraint. This also supplies a compatible clock history. Checking only at inspection time misses incompatible observations from the past. Swift rounds bounds outwards to accommodate floating-point arithmetic.

The legacy clock estimate can fall back to a median for playback. The diagnostic independently reports disagreement when its own accepted observations have no common history under the drift assumption. Both use monotonic clock readings and leave audio callback timing untouched.

## Reproduce the checks

Run the engine tests from the repository root with `swift test --package-path EchoelStudio/Engine --filter Jam`. To independently compare the production Swift implementation with a linear program, run `python3 docs/research/jam-clock/check_bounds.py` with Swift on PATH and Python 3.10+, NumPy and SciPy installed. The oracle minimizes and maximizes the offset at the last knot while constraining only adjacent knot rates. It checks both endpoints of feasible histories and rejection of contradictory histories.

For a listening test, let two consenting players trade a phrase and then improvise over a shared count-in. Record output onsets with an independent calibrated reference at both ends, with permission. Log predicted bounds and measured clock and audio differences separately. Ask each player whether they could hear, answer and change the other's idea. Publish network and audio timing apart from any voluntary feedback about connection.

[Four-timestamp measurement in RFC 5905, section 8](https://www.rfc-editor.org/rfc/rfc5905#section-8)
