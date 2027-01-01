//! P1 clock and permit rules, V2 receive commit, A1 activation and A2 handoff.
use super::*;

const NS: u128 = 1_000_000;
const MAX: u128 = u64::MAX as u128;
const LAST_SAMPLE: u64 = u64::MAX - 121_000_000_000;

#[kani::proof]
fn a1_first_grant_at_commit() {
    let (now, auth, hard, offer, evidence): (u64, u64, u64, u64, u64) = kani::any();
    let eligible: bool = kani::any();
    let (grant, proof) = permit::initial_rotation(eligible, now, auth.min(hard), offer, evidence);

    let t = u128::from(now);
    let until = u128::from(offer).min(auth.into()).min(hard.into());
    let left = until.saturating_sub(t);
    let install = eligible && left >= 1001 * NS;
    let display = install && u128::from(evidence) >= t + NS;
    assert!(grant.map(u128::from) == install.then_some(until));
    assert!(
        u128::from(proof)
            == if display {
                until.min(evidence.into())
            } else {
                0
            }
    );

    kani::cover!(eligible && left == 999 * NS && grant.is_none(), "999 ms");
    kani::cover!(eligible && left == 1000 * NS && grant.is_none(), "1000 ms");
    kani::cover!(
        eligible && left == 1001 * NS - 1 && grant.is_none(),
        "1 ns before threshold"
    );
    kani::cover!(
        left == 1001 * NS && grant.is_some() && proof > now,
        "1001 ms"
    );
    kani::cover!(
        !eligible && left > 1001 * NS && grant.is_none(),
        "suspended base"
    );
    kani::cover!(
        install && u128::from(evidence) + 1 == t + NS && proof == 0,
        "sub-ms proof"
    );
    kani::cover!(
        install && u128::from(evidence) == t + NS && proof == evidence,
        "first visible ms"
    );
    kani::cover!(
        install && hard < offer && hard < auth && grant == Some(hard),
        "hard cap"
    );
    kani::cover!(
        install && auth < offer && auth < hard && grant == Some(auth),
        "auth cap"
    );
}

#[kani::proof]
fn a2_receipt_limits_and_generation() {
    let (issued, observed): (u64, Option<u64>) = kani::any();
    kani::assume(issued != 0 && issued % 2 == 0);
    kani::assume(observed.is_none_or(|g| g != 0 && g % 2 == 0));
    let previous: bool = kani::any();
    let (original, at_issue, current, source, auth, now): (u64, u64, u64, u64, u64, u64) =
        kani::any();
    let trial = Receipt {
        generation: issued + u64::from(previous),
        until: original,
    };
    let receipt = trial.for_delivery(at_issue);
    assert!(receipt.generation == trial.generation);
    assert!(receipt.until == original.min(at_issue));
    let result = receipt.for_delivery(current).remaining_ns(
        now,
        auth,
        source,
        observed.ok_or(Failure::Denied),
    );
    let live = now < original && now < at_issue && now < current && now < auth && now < source;
    if live && observed == Some(issued) {
        assert!(result.is_ok_and(|left| {
            let end = u128::from(now) + u128::from(left);
            // Every limit is respected and at least one is tight.
            let le = |d: u64| end <= u128::from(d);
            let eq = |d: u64| end == u128::from(d);
            le(original)
                && le(at_issue)
                && le(current)
                && le(auth)
                && le(source)
                && (eq(original) || eq(at_issue) || eq(current) || eq(auth) || eq(source))
        }));
    } else {
        assert!(result == Err(Failure::Denied));
    }
    kani::cover!(!previous && result == Ok(1), "valid last ns");
    kani::cover!(previous && result == Ok(MS), "previous whole millisecond");
    kani::cover!(
        previous && result == Ok(MS - 1),
        "less than one source millisecond"
    );
    kani::cover!(
        previous
            && at_issue < original
            && at_issue < current
            && at_issue < source
            && now == at_issue
            && now < auth
            && observed == Some(issued)
            && result.is_err(),
        "renewal cannot extend the previous frame"
    );
    kani::cover!(
        current < receipt.until && result.is_ok() && current < auth && current < source,
        "shorter active grant"
    );
    kani::cover!(
        live && observed.is_none() && result.is_err(),
        "cancelled binding"
    );
    kani::cover!(
        live && observed.is_some_and(|g| g != issued) && result.is_err(),
        "stale generation"
    );
    kani::cover!(
        live && auth < receipt.until && auth < source && auth < current && result.is_ok(),
        "authorization caps delivery"
    );
}

#[kani::proof]
fn a2_receipt_history() {
    let (binding, current, fresh, cut): (u64, u64, u64, u64) = kani::any();
    // fresh_token is monotone, nonzero and even. The first stamp is the
    // binding generation. All nonempty stamps precede the new one.
    kani::assume(binding > 0 && binding % 2 == 0);
    kani::assume(binding <= current && current % 2 == 0);
    kani::assume(current < fresh && fresh % 2 == 0);
    let (tag, until): (u64, u64) = kani::any();
    let input = Receipt {
        generation: tag,
        until,
    };
    let stamp = tag & !PREVIOUS;
    let mut history = ReceiptHistory::new(current);
    let mut expected = (stamp == current).then_some(until.min(cut));
    let mut evicted = false;
    let mut upper = current;
    for (i, slot) in history.earlier.iter_mut().enumerate() {
        let (generation, bound): (u64, u64) = kani::any();
        kani::assume(generation == 0 || (generation < upper && generation % 2 == 0));
        upper = generation;
        *slot = Receipt {
            generation,
            until: bound,
        };
        if generation != 0 && generation == stamp {
            evicted = i + 1 == RECEIPT_HISTORY;
            if !evicted {
                expected = Some(until.min(bound).min(cut));
            }
        }
    }
    let before = history.earlier;
    history.shorten(cut, fresh);
    assert!(history.current == fresh);
    for (i, slot) in history.earlier.iter().enumerate() {
        if i == 0 {
            assert!(slot.generation == current && slot.until == cut);
        } else {
            assert!(slot.generation == before[i - 1].generation);
            assert!(slot.until == before[i - 1].until.min(cut));
        }
    }
    // A receipt issued after the cut already carries its own issue limit.
    if stamp == fresh {
        expected = Some(until);
    }
    let resolved = history.resolve(input, binding);
    let accepted = resolved.is_ok();
    if let Some(d) = expected {
        assert!(resolved.is_ok_and(|r| r.until == d && r.generation == binding + tag % 2));
    } else {
        assert!(matches!(resolved, Err(Failure::Denied)));
    }
    kani::cover!(stamp == current && until > cut && accepted, "new cut");
    kani::cover!(
        stamp < current && expected == Some(cut) && until > cut,
        "tighter cut"
    );
    kani::cover!(
        stamp < current && expected.is_some_and(|d| d < cut && d < until),
        "older cut"
    );
    kani::cover!(stamp == fresh && cut < until && accepted, "new receipt");
    kani::cover!(evicted && !accepted, "evicted stamp");
    kani::cover!(stamp == 0 && !accepted, "empty stamp");
}

#[kani::proof]
fn v2_receive_commit() {
    let (now, source, auth, hard): (u64, u64, u64, u64) = kani::any();
    let grant: Option<u64> = kani::any();
    let (previous, eligible): (bool, bool) = kani::any();
    let (issued, observed): (u64, Option<u64>) = kani::any();
    // fresh_token issues nonzero even generations. Binding::generation
    // reports cancellation, a transition or permanent closure as Denied.
    kani::assume(issued != 0 && issued % 2 == 0);
    kani::assume(observed.is_none_or(|g| g != 0 && g % 2 == 0));
    // Without a new grant only a previous source can reach this check.
    kani::assume(previous || grant.is_some());
    let active = permit::round_deadline(grant, hard);
    let receipt = Receipt {
        generation: issued | if previous { PREVIOUS } else { 0 },
        until: auth.min(if previous { source } else { active }),
    };
    let result =
        receipt.check_receive_commit(now, active, eligible, observed.ok_or(Failure::Denied));
    // Independently require every individual limit and the original token.
    let live = now < hard && grant.is_none_or(|d| now < d);
    let in_source = if previous { now < source } else { live };
    let stale = !eligible || now >= auth || !in_source;
    let matching = observed == Some(issued);
    assert!(result.is_ok() == (!stale && live && matching));
    assert!((result == Err(Failure::Stale)) == stale);
    assert!((result == Err(Failure::Denied)) == (!stale && (!live || !matching)));
    kani::cover!(!previous && result.is_ok(), "active commit");
    kani::cover!(
        previous && grant.is_none() && result.is_ok(),
        "previous before first grant"
    );
    kani::cover!(
        previous
            && grant == Some(active)
            && active < source
            && u128::from(now) + 1 == u128::from(active)
            && result.is_ok(),
        "one ns left"
    );
    kani::cover!(
        previous
            && now > 0
            && now == active
            && grant == Some(now)
            && now < hard
            && matching
            && result == Err(Failure::Denied),
        "active expired before source"
    );
    kani::cover!(
        previous
            && now > 0
            && now == source
            && now < auth
            && live
            && matching
            && eligible
            && result == Err(Failure::Stale),
        "source expired"
    );
    kani::cover!(
        !eligible && live && in_source && now < auth && matching && result == Err(Failure::Stale),
        "leaf expired"
    );
    kani::cover!(
        observed.is_none() && live && result == Err(Failure::Denied),
        "unbound"
    );
    kani::cover!(
        observed.is_some() && live && result == Err(Failure::Denied),
        "changed token"
    );
}

#[kani::proof]
fn p1_clock_sample() {
    let previous: u64 = kani::any();
    let reading: Option<u64> = kani::any();
    let mut last = previous;
    let result = permit::sample(&mut last, reading.ok_or("unavailable"));
    let valid = reading.is_some_and(|t| t >= previous && u128::from(t) + 121_000 * NS <= MAX);
    if valid {
        assert!(result == Ok(reading.unwrap()) && last == reading.unwrap());
        assert!(u128::from(last) + 3000 * NS <= MAX);
    } else {
        assert!(result == Err(VOICE_INTERNAL) && last == previous);
    }

    kani::cover!(result == Ok(LAST_SAMPLE), "last admissible nanosecond");
    kani::cover!(
        reading == Some(LAST_SAMPLE + 1) && previous == 0 && !valid,
        "above clock ceiling"
    );
    kani::cover!(previous == 1 && reading == Some(0) && !valid, "backwards");
    kani::cover!(reading.is_none() && !valid, "missing clock");
    kani::cover!(
        previous == 0 && result == Ok(60_000_000_000),
        "jump over a permit"
    );
}

#[kani::proof]
fn p1_claim_and_cancel() {
    let current: Option<(Id, u64)> = kani::any();
    let token: Id = kani::any();
    let round: Id = kani::any();
    let active: Id = kani::any();
    let matches = current.is_some_and(|(t, _)| t == token);
    let mut slot = current;
    let claimed = permit::claim(&mut slot, token, round, active);
    if matches && round == active {
        assert!(claimed == Ok(current.unwrap().1) && slot.is_none());
        assert!(permit::claim(&mut slot, token, round, active) == Err(STATE));
    } else {
        assert!(claimed == Err(STATE) && slot == current);
    }

    // The decode-error path goes straight to cancel, independent of the round.
    let mut cancelled = current;
    let removed = permit::consume(&mut cancelled, token);
    if matches {
        assert!(removed == Some(current.unwrap().1) && cancelled.is_none());
    } else {
        assert!(removed.is_none() && cancelled == current);
    }
    kani::cover!(claimed.is_ok(), "one successful claim");
    kani::cover!(
        matches && round != active && claimed.is_err(),
        "wrong round"
    );
    kani::cover!(
        current.is_some() && !matches && round == active,
        "late reply"
    );
    kani::cover!(removed.is_some(), "cancel current");
    kani::cover!(current.is_none(), "no ticket");
}

#[kani::proof]
fn p1_permit_deadline() {
    let ttl: u64 = kani::any();
    let refresh: u64 = kani::any();
    let auth: u64 = kani::any();
    let hard: u64 = kani::any();
    // Every timestamp that can ever be accepted can also follow zero.
    let Ok(start) = permit::sample(&mut 0, Ok(kani::any())) else {
        return;
    };
    let result = permit::deadline(start, ttl, refresh, auth, hard);
    if ttl == 0 || ttl > 3000 || refresh != 1000 {
        assert!(result == Err(INVALID));
    } else {
        let requested = u128::from(start) + u128::from(ttl) * NS;
        let expected = requested.min(auth.into()).min(hard.into());
        assert!(requested <= MAX);
        assert!(result.map(u128::from) == Ok(expected));
        kani::cover!(ttl == 1 && expected == requested, "minimum duration");
        kani::cover!(
            ttl == 3000 && start == LAST_SAMPLE && expected == requested,
            "maximum at the clock ceiling"
        );
        kani::cover!(
            start < auth && expected < requested && auth < hard,
            "authorization clips"
        );
        kani::cover!(
            start < hard && expected < requested && hard < auth,
            "hard limit clips"
        );
    }
    kani::cover!(ttl == 0 && refresh == 1000, "zero TTL");
    kani::cover!(ttl == 3001 && refresh == 1000, "excess TTL");
    kani::cover!(ttl == 3000 && refresh != 1000, "bad refresh");
}

#[kani::proof]
fn p1_commit_boundaries() {
    let now: u64 = kani::any();
    let end: u64 = kani::any();
    let hard: u64 = kani::any();
    let grant: Option<u64> = kani::any();
    let previous = permit::round_deadline(grant, hard);
    let commit = permit::can_commit(now, end, previous);
    let t = u128::from(now);
    let old = grant.map_or(MAX, u128::from).min(hard.into());
    let new = u128::from(end);
    assert!(u128::from(previous) == old);
    assert!(commit == (t < old.min(new)));

    // Use the same reachable deadlines as the control traces and Rust tests.
    let renewal = grant == Some(2_000_000_000) && end == 4_900_000_000 && hard == 6_000_000_000;
    let shorter = grant == Some(3_000_000_000) && end == 1_500_000_000 && hard == 6_000_000_000;
    kani::cover!(
        grant.is_none() && end == 2_000_000_000 && hard == 6_000_000_000 && commit,
        "first permit"
    );
    kani::cover!(
        grant.is_none() && hard == 6_000_000_000 && old == t && t == new && !commit,
        "hard expiry without a grant"
    );
    kani::cover!(renewal && t + 1 == old && commit, "old minus 1 ns");
    kani::cover!(renewal && t == old && !commit, "old equality");
    kani::cover!(renewal && t == old + 1 && !commit, "old plus 1 ns");
    kani::cover!(shorter && t + 1 == new && commit, "new minus 1 ns");
    kani::cover!(shorter && t == new && !commit, "new equality");
    kani::cover!(shorter && t == new + 1 && !commit, "new plus 1 ns");
}

#[kani::proof]
fn p1_authorization() {
    let start: u64 = kani::any();
    let ms: u64 = kani::any();
    let now: u64 = kani::any();
    let previous: u64 = kani::any();
    let grant: Option<u64> = kani::any();
    let result = permit::authorization(start, ms, now, previous);
    let duration = u128::from(ms) * NS;
    let deadline = u128::from(start) + duration;
    let t = u128::from(now);
    let old = u128::from(previous);
    let sampled = start <= now && now <= LAST_SAMPLE;
    if old != 0 && old <= t {
        assert!(result == Ok(None));
    } else if deadline > MAX {
        assert!(result == Err(STATE));
    } else if deadline <= t {
        assert!(result == Ok(None));
    } else {
        let end = result.unwrap().unwrap();
        assert!(u128::from(end) == deadline);
        let capped = permit::cap(grant, end);
        assert!(capped.map(u128::from) == grant.map(|g| u128::from(g).min(deadline)));
        kani::cover!(
            sampled && previous == 0 && grant.is_none(),
            "first authorization"
        );
        kani::cover!(
            sampled && deadline < old && grant.is_some_and(|g| g > end && g <= previous),
            "shorter authorization caps a grant"
        );
        kani::cover!(
            sampled && t + 1 == old && deadline > old,
            "renew 1 ns early"
        );
    }
    kani::cover!(
        sampled && duration > MAX && result.is_err(),
        "multiply overflow"
    );
    kani::cover!(
        sampled && duration <= MAX && deadline > MAX && result.is_err(),
        "add overflow"
    );
    kani::cover!(
        sampled && old != 0 && t == old && deadline > MAX && result == Ok(None),
        "expiry despite overflow"
    );
    kani::cover!(
        sampled && old != 0 && t == old && deadline > old && deadline <= MAX && result == Ok(None),
        "old authorization expired"
    );
    kani::cover!(
        sampled && t == deadline && result == Ok(None),
        "new authorization expired"
    );
}

#[kani::proof]
#[kani::solver(z3)]
fn p1_visible_milliseconds() {
    let until: u64 = kani::any();
    let done: u64 = kani::any();
    let result = crate::clock::visible_ms(until, done);
    let left = u128::from(until).saturating_sub(u128::from(done));
    // Check the subtraction separately so the solver can share the dividend
    // across the production division and its independent wide counterpart.
    let delta = until.saturating_sub(done);
    assert!(left == u128::from(delta));
    let whole = u128::from(delta) / NS;
    assert!(result.map(u128::from) == (whole != 0).then_some(whole));
    kani::cover!(until < done && result.is_none(), "already expired");
    kani::cover!(
        left == NS - 1 && result.is_none(),
        "less than one millisecond"
    );
    kani::cover!(left == NS && result == Some(1), "one millisecond");
    kani::cover!(left == 2 * NS - 1 && result == Some(1), "round down");
    kani::cover!(left == MAX, "full width");
}
