//! A1. Native timestamps are absolute. Host measurements are ages at op 68.
use super::*;

const NS: u128 = 1_000_000;

#[kani::proof]
fn a1_rotation_limits() {
    let (challenge, freeze, start): (u64, u64, u64) = kani::any();
    // Session::sample bounds every successful read. Keep the ordering
    // independent to exercise both rejection paths.
    kani::assume(start <= u64::MAX - 121_000_000_000);
    let ages @ [qa, aa, sa]: [u64; 3] = kani::any();
    let (cap, grace, continuous): (u64, u64, u64) = kani::any();
    let granted: bool = kani::any();
    let grant: Option<(u64, u64)> = kani::any();
    let result = Anchors {
        challenge,
        freeze,
        start,
    }
    .limits(ages, cap, grace, continuous, granted, grant);

    let native_order = challenge <= freeze && freeze <= start;
    let age_order = sa <= aa && aa <= qa;
    let fields = qa <= 120_000 && grace <= 1000 && continuous <= 1;
    let host_ok = cap > 0 && cap <= 3000;
    let grant_ok = grant.is_none_or(|(ttl, refresh)| ttl > 0 && ttl <= 3000 && refresh == 1000);
    let timing = native_order && age_order && fields;
    let valid = timing && host_ok && grant_ok;
    assert!(result.is_ok() == valid);
    kani::cover!(
        !native_order && age_order && fields && host_ok && grant_ok && result.is_err(),
        "inconsistent native anchors"
    );
    kani::cover!(
        native_order && !age_order && fields && host_ok && grant_ok && result.is_err(),
        "inconsistent host ages"
    );
    kani::cover!(
        timing && host_ok && grant == Some((3000, 999)) && result.is_err(),
        "bad refresh"
    );
    kani::cover!(
        timing && host_ok && grant == Some((3001, 1000)) && result.is_err(),
        "long grant"
    );
    kani::cover!(
        timing && cap == 0 && grant.is_none() && result.is_err(),
        "missing host allowance"
    );
    let Ok(limits) = result else { return };

    // Use wide durations. Age consumes the budget before queueing starts.
    let b = u128::from(start);
    let host_end = |age: u64, budget: u64| {
        let remaining = if age < budget {
            u128::from(budget) - u128::from(age)
        } else {
            0
        };
        b + remaining * NS
    };
    let cap_end = b + u128::from(cap) * NS;
    let switch = host_end(sa, 1000);
    let proof = (u128::from(challenge) + 5000 * NS)
        .min(host_end(qa, 5000))
        .min(switch);
    let grace_end = (b + u128::from(grace) * NS).min(switch);
    assert!(u128::from(limits.proof) == proof);
    assert!(u128::from(limits.grace) == grace_end);
    assert!(
        u128::from(limits.host)
            == if cap == 3000 {
                u128::from(u64::MAX)
            } else {
                cap_end
            }
    );
    if let Some((ttl, _)) = grant
        && granted
        && continuous != 0
    {
        let native = u128::from(freeze) + u128::from(ttl) * NS;
        let host = host_end(aa, ttl);
        assert!(u128::from(limits.grant) == native.min(host).min(cap_end));
        kani::cover!(
            native < host && native < cap_end && native > b,
            "native freeze"
        );
        kani::cover!(host < native && host < cap_end && host > b, "host age");
        kani::cover!(cap_end < native && cap_end < host, "host cap");
        kani::cover!(aa >= ttl && limits.grant <= start, "spent grant");
    } else {
        assert!(limits.grant == 0);
    }
    kani::cover!(
        grant.is_none() && cap == 2999,
        "null grant with host deadline"
    );
    kani::cover!(
        grant.is_some() && !granted && continuous == 1,
        "no grant at freeze"
    );
    kani::cover!(
        grant.is_some() && granted && continuous == 0,
        "continuity veto"
    );
    kani::cover!(qa == 5000 && proof == b && grace_end > b, "proof expiry");
    kani::cover!(sa == 1000 && proof <= b && grace_end == b, "switch expiry");
    kani::cover!(
        start == u64::MAX - 121_000_000_000 && limits.grant > start,
        "clock ceiling"
    );
}
