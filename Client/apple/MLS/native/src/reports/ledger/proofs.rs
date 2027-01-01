//! Single-step contracts for active reports and cross-round revision floors.
use super::*;
use crate::reports::proofs::{any_scope, legal_row};

// K1. Exercise the actual two-direction send loop with a fallible event
// recorder in place of serialization and sealing. No CBOR output is needed.
#[kani::proof]
#[kani::unwind(33)]
fn k1_send_spends_each_attempt() {
    let (now, before, received, fail_at): (u64, [u64; 2], [u64; 2], u8) = kani::any();
    let peer = |i: usize| {
        let direction = |label| Direction {
            key: Box::new(Zeroizing::new([0xa5; 32])),
            x: V::Integer(label),
        };
        Peer {
            keys: Directions {
                send: direction((i as u8).into()),
                recv: direction(2.into()),
            },
            window: Window {
                sent: before[i],
                received: received[i],
                ..Window::default()
            },
        }
    };
    // Drop of recursive CBOR contexts is outside the counter contract.
    let mut active = std::mem::ManuallyDrop::new(Active {
        id: [9; 32],
        peers: vec![peer(0), peer(1)],
    });
    let mut calls = 0;
    let result = active.send(now, |direction, seq, echo| {
        let i = calls;
        assert!(i < 2);
        assert!(matches!(&direction.x, V::Integer(label) if *label == (i as u8).into()));
        assert!(u128::from(seq) == u128::from(before[i]) + 1 && echo == received[i]);
        calls += 1;
        if calls == usize::from(fail_at) {
            Err(AUTH)
        } else {
            Ok(seq)
        }
    });
    let first = before[0] < u64::MAX;
    let second = first && fail_at != 1 && before[1] < u64::MAX;
    assert!(calls == usize::from(first) + usize::from(second));
    for i in 0..2 {
        let window = &active.peers[i].window;
        assert!(u128::from(window.sent) == u128::from(before[i]) + u128::from(i < calls));
        if i < calls {
            assert!(window.recent[window.sent as usize % 8] == (window.sent, now));
        }
        let spent_last = i < calls && window.sent == u64::MAX;
        let direction = &active.peers[i].keys.send;
        assert!(direction.key.as_slice() == [if spent_last { 0 } else { 0xa5 }; 32]);
    }
    if (first && fail_at == 1) || (second && fail_at == 2) {
        assert!(matches!(result, Err(AUTH)));
    } else if !second {
        assert!(matches!(result, Err(STATE)));
    } else {
        assert!(
            result
                .as_ref()
                .is_ok_and(|out| out.as_slice() == [before[0] + 1, before[1] + 1])
        );
    }
    kani::cover!(result.is_ok() && before == [0, 0], "two first packets");
    kani::cover!(
        result.is_ok() && active.peers[1].window.sent == u64::MAX,
        "last packet"
    );
    kani::cover!(
        matches!(result, Err(AUTH)) && calls == 1,
        "first attempt fails"
    );
    kani::cover!(
        matches!(result, Err(AUTH)) && calls == 2,
        "second attempt fails"
    );
    kani::cover!(
        matches!(result, Err(STATE)) && calls == 0,
        "first exhausted"
    );
    kani::cover!(
        matches!(result, Err(STATE)) && calls == 1,
        "second exhausted"
    );
    kani::cover!(
        matches!(result, Err(AUTH)) && fail_at == 2 && before[1] == u64::MAX - 1,
        "failed final seal"
    );
}

// R1. The two evidence clocks can be capped independently. P1 proves
// clock::visible_ms for any deadline; check the selection before it and
// the display policy for every possible result (including a zero input).
#[kani::proof]
fn r1_peer_display_requires_evidence() {
    let window = Window {
        until: kani::any(),
        initial: kani::any(),
        ..Window::default()
    };
    let end = window.evidence_end();
    assert!(end >= window.until && end >= window.initial);
    assert!(end == window.until || end == window.initial);

    let floor = Floor {
        row: Row {
            rev: kani::any(),
            mask: kani::any(),
        },
        conflict: kani::any(),
    };
    let duration: Option<u64> = kani::any();
    let (mask, left, status) = floor.display(duration);
    let visible = !floor.conflict && duration.is_some_and(|ms| ms > 0);
    assert!(mask == visible.then_some(floor.row.mask));
    assert!(left == if visible { duration.unwrap() } else { 0 });
    assert!((status == "conflict") == floor.conflict);
    assert!((status == "fresh") == visible);
    assert!((status == "pending") == (!visible && !floor.conflict));
    kani::cover!(
        window.until < window.initial && end == window.initial,
        "initial evidence"
    );
    kani::cover!(
        window.initial < window.until && end == window.until,
        "ordinary evidence"
    );
    kani::cover!(
        floor.conflict && duration == Some(1) && mask.is_none(),
        "conflict despite evidence"
    );
    kani::cover!(left == 1 && mask == Some(0), "fresh zero");
    kani::cover!(
        duration.is_none() && !floor.conflict && mask.is_none(),
        "pending"
    );
    kani::cover!(left > 1 && mask.is_some_and(|m| m > 0), "fresh nonzero");
}

fn paired_ready(scope: Scope, local: Row, incoming: Row) -> Prepared {
    let direction = || Direction {
        key: Box::new(Zeroizing::new([0; 32])),
        x: V::Null,
    };
    let mut ready = Prepared::new(scope, 0);
    ready.active.push(Directions {
        send: direction(),
        recv: direction(),
    });
    ready.verified = Some(Snapshot {
        inbound: [0; 48],
        rows: vec![local, incoming],
    });
    ready
}

// R1. The same mandatory check is used by VERIFY_READY, TRUST_CHECK and
// activation. Either local or peer rows may have advanced after verification.
#[kani::proof]
#[kani::unwind(49)]
fn r1_merge_rechecks_the_live_floor() {
    let scope = Scope {
        revision: 4,
        rh: [1; 48],
        me: 0,
        count: 2,
    };
    let same: bool = kani::any();
    let previous = if same {
        scope
    } else {
        Scope {
            revision: 3,
            rh: [2; 48],
            ..scope
        }
    };
    let visible = legal_row(2, 0);
    let proposal = legal_row(2, 0);
    let snapshot = legal_row(2, 0);
    let issued = legal_row(2, 0);
    let peer = Floor {
        row: legal_row(2, 1),
        conflict: kani::any(),
    };
    let incoming = legal_row(2, 1);
    let id = [9; 32];
    let mut ledger = Ledger {
        current: Some(Baseline {
            scope: previous,
            rows: vec![
                Floor {
                    row: visible,
                    conflict: false,
                },
                peer,
            ],
            issued,
        }),
        active: None,
        next: None,
    };
    ledger.prepare(id, scope, 120 * SECOND);
    ledger.next.as_mut().unwrap().local = proposal;
    // merge only counts the directions. Keep their recursive CBOR drop glue
    // and key destruction outside this harness.
    let ready = std::mem::ManuallyDrop::new(paired_ready(scope, snapshot, incoming));
    let result = ledger.merge(id, &ready, 0);
    let local = if same && visible.rev > proposal.rev {
        visible
    } else {
        proposal
    };
    let local_clash = same && proposal.rev == visible.rev && proposal.mask != visible.mask;
    let snapshot_clash = snapshot.rev == local.rev && snapshot.mask != local.mask;
    let peer_clash = same && incoming.rev == peer.row.rev && incoming.mask != peer.row.mask;
    let clash = local_clash || snapshot_clash || peer_clash;
    assert!(matches!(result, Err(AUTH)) == clash);
    if !clash {
        let (merged, deadlines) = result.unwrap();
        assert!(merged.rows[0].row == local);
        assert!(merged.issued == if same { issued } else { local });
        let keep = same && incoming.rev <= peer.row.rev;
        let next = merged.rows[1];
        assert!(next.row == if keep { peer.row } else { incoming });
        assert!(next.conflict == (keep && peer.conflict));
        assert!(deadlines.len() == 1);
        assert!((deadlines[0] != 0) == (!same || incoming.rev >= peer.row.rev));
        kani::cover!(
            same && incoming.rev < peer.row.rev && deadlines[0] == 0,
            "older ready"
        );
        kani::cover!(
            keep && incoming == peer.row && next.conflict,
            "persistent conflict"
        );
        kani::cover!(
            same && peer.conflict && incoming.rev > peer.row.rev,
            "fresh higher ready"
        );
        kani::cover!(
            !same && incoming.rev < peer.row.rev,
            "independent membership"
        );
        kani::cover!(
            same && snapshot == proposal && visible.rev > snapshot.rev,
            "local advanced after snapshot"
        );
        kani::cover!(same && proposal.rev > visible.rev, "proposal is newer");
        kani::cover!(!same && visible.rev > proposal.rev, "independent local row");
        kani::cover!(same && issued.rev > local.rev, "preserve reserved revision");
    }
    let rows = &ledger.current.as_ref().unwrap().rows;
    assert!(rows[0].row == visible);
    let original = rows[1];
    assert!(original.row == peer.row && original.conflict == peer.conflict);
    kani::cover!(
        peer_clash && !peer.conflict && !local_clash && !snapshot_clash,
        "mandatory conflict"
    );
    kani::cover!(
        local_clash && !peer_clash && !snapshot_clash,
        "local floor conflict"
    );
    kani::cover!(
        snapshot_clash && !peer_clash && !local_clash,
        "snapshot conflict"
    );
    let _empty = std::mem::ManuallyDrop::new(ledger.active);
}

// A rotation's supplement must never repair a mandatory conflict or inherit
// the ready deadline. Exercise the production plan before key installation.
#[kani::proof]
#[kani::unwind(49)]
fn r1_activation_orders_ready_and_supplement() {
    let (id, base) = ([9; 32], [8; 32]);
    let scope = Scope {
        revision: 4,
        rh: [1; 48],
        me: 0,
        count: 2,
    };
    let local = Row { rev: 1, mask: 2 };
    let prior = Floor {
        row: legal_row(2, 1),
        conflict: kani::any(),
    };
    let mandatory = legal_row(2, 1);
    let extra = legal_row(2, 1);
    let rotate: bool = kani::any();
    // A genuine rotation has the same roster. Ordinary activation may
    // also rebuild against a different membership.
    let same = rotate || kani::any();
    let previous = if same {
        scope
    } else {
        Scope {
            revision: 3,
            rh: [2; 48],
            ..scope
        }
    };
    let incomplete = rotate && kani::any();
    let supplied = rotate && kani::any();
    let (now, end, until): (u64, u64, u64) = kani::any();
    kani::assume(now < end && now < 120 * SECOND);
    let mut ledger = std::mem::ManuallyDrop::new(Ledger {
        current: Some(Baseline {
            scope: previous,
            rows: vec![
                Floor {
                    row: local,
                    conflict: false,
                },
                prior,
            ],
            issued: local,
        }),
        active: None,
        next: None,
    });
    ledger.prepare(id, scope, 120 * SECOND);
    ledger.set(id, local.mask, now).unwrap();
    // Installation and recursive CBOR destruction are outside the plan.
    let ready = std::mem::ManuallyDrop::new(paired_ready(scope, local, mandatory));
    let decision = Activation {
        base,
        host_until: end,
        grant_until: end,
        proof_until: until,
        grace_until: 0,
        rows: if incomplete {
            vec![]
        } else {
            vec![supplied.then_some(rotation::Supplement {
                row: extra,
                state: 0,
                sequence: 0,
            })]
        },
    };
    let result = ledger.activation_plan(id, &ready, now, end, rotate.then_some((&decision, until)));
    let original = ledger.current.as_ref().unwrap().rows[1];
    assert!(ledger.active.is_none() && ledger.next.is_some());
    assert!(original.row == prior.row && original.conflict == prior.conflict);
    let prior = if same { prior } else { Floor::default() };
    if mandatory.rev == prior.row.rev && mandatory.mask != prior.row.mask {
        assert!(matches!(result, Err(AUTH)));
        kani::cover!(
            !incomplete && supplied && extra.rev > mandatory.rev && now < until,
            "higher supplement cannot mask conflict"
        );
        return;
    }
    if incomplete {
        assert!(matches!(result, Err(STATE)));
        kani::cover!(mandatory.rev > prior.row.rev, "missing direction");
        return;
    }
    let (baseline, windows, fresh) = result.unwrap();
    assert!(baseline.scope == scope && baseline.rows[0].row == local);
    let peer = baseline.rows[1];
    let live = if mandatory.rev > prior.row.rev {
        mandatory
    } else {
        prior.row
    };
    let conflict = mandatory.rev <= prior.row.rev && prior.conflict;
    let higher = supplied && extra.rev > live.rev;
    let mismatch = supplied && extra.rev == live.rev && extra.mask != live.mask;
    let evidence = higher || (supplied && extra == live && !conflict);
    assert!(peer.row == if higher { extra } else { live });
    assert!(peer.conflict == (!higher && (conflict || mismatch)));
    assert!(fresh == (evidence && now < until));
    assert!(windows.len() == 1);
    let w = &windows[0];
    assert!(w.sent == 0 && w.received == 0 && w.used_echo == 0 && w.recent == [(0, 0); 8]);
    let ordinary = !rotate && mandatory.rev >= prior.row.rev;
    assert!(w.until == if ordinary { (5 * SECOND).min(end) } else { 0 });
    assert!(w.initial == if evidence { until.min(end) } else { 0 });
    kani::cover!(
        rotate && !supplied && mandatory.rev > prior.row.rev && now < 5 * SECOND,
        "ready evidence cleared"
    );
    kani::cover!(
        ordinary && end < 5 * SECOND && w.until == end,
        "ordinary ready capped"
    );
    kani::cover!(
        !same && mandatory.rev < original.row.rev && w.until > now,
        "new roster ready"
    );
    kani::cover!(
        higher && conflict && now < until,
        "higher supplement resolves conflict"
    );
    kani::cover!(mismatch && !conflict, "supplement raises conflict");
    kani::cover!(
        supplied && extra.rev < live.rev && !conflict,
        "older supplement ignored"
    );
    kani::cover!(evidence && until > end, "initial proof capped");
    kani::cover!(evidence && until == now, "initial proof expired");
}

// V2. A trust echo must advance strictly, including with a newer packet sequence.
#[kani::proof]
fn v2_strict_report_echo() {
    let (seq, echo, now, end): (u64, u64, u64, u64) = kani::any();
    kani::assume(now <= u64::MAX - 5_000_000_000);
    let mut window = Window {
        sent: kani::any(),
        received: kani::any(),
        recent: kani::any(),
        used_echo: kani::any(),
        until: kani::any(),
        initial: kani::any(),
    };
    let (sent, recent, used) = (window.sent, window.recent, window.used_echo);
    let (received, initial, until) = (window.received, window.initial, window.until);
    let (saved, t) = recent[(echo & 7) as usize];
    let row = Row {
        rev: kani::any(),
        mask: kani::any(),
    };
    let before = Floor {
        row: Row {
            rev: kani::any(),
            mask: kani::any(),
        },
        conflict: kani::any(),
    };
    let mut floor = before;
    let new = seq > received;
    let changed = row.rev > before.row.rev;
    let accepted = changed || (row == before.row && !before.conflict);
    let invalidate =
        new && (changed || before.conflict || (row.rev == before.row.rev && row != before.row));
    let deadline = u128::from(t) + 5_000_000_000;
    let live = saved == echo && t <= now && u128::from(now) < deadline;
    let refresh = new && accepted && live && echo > used;
    let capped = deadline
        .min(u128::from(now) + 3_000_000_000)
        .min(u128::from(end)) as u64;

    window.receive(&mut floor, row, seq, echo, now, end);
    assert!(window.received == seq.max(received));
    assert!(window.sent == sent && window.recent == recent);
    assert!(window.used_echo == if refresh { echo } else { used });
    assert!(window.initial == if refresh || invalidate { 0 } else { initial });
    assert!(
        window.until
            == if refresh {
                capped
            } else if invalidate {
                0
            } else {
                until
            }
    );
    kani::cover!(
        new && accepted
            && live
            && echo == used
            && echo > 0
            && !invalidate
            && window.until == until
            && until < capped,
        "equal trust echo cannot renew"
    );
    kani::cover!(refresh && window.until > now && !changed, "strict advance");
    kani::cover!(
        refresh && changed && window.until == end && now < end,
        "new row capped"
    );
    kani::cover!(
        new && live && echo > used && floor.conflict && window.until == 0,
        "conflict"
    );
    kani::cover!(
        new && accepted
            && saved == echo
            && echo > used
            && u128::from(now) == deadline
            && window.used_echo == used,
        "trust echo expiry"
    );
}

#[kani::proof]
fn k1_reserve_advances_or_stops() {
    assert!(Window::default().sent == 0);
    let sent: u64 = kani::any();
    let mut window = Window {
        sent,
        received: kani::any(),
        recent: kani::any(),
        used_echo: kani::any(),
        until: kani::any(),
        initial: kani::any(),
    };
    let now: u64 = kani::any();
    let prior = window.recent;
    let result = window.reserve(now);

    if sent == u64::MAX {
        assert!(result == Err(STATE));
        assert!(window.sent == sent);
    } else {
        assert!(u128::from(window.sent) == u128::from(sent) + 1);
        assert!(result == Ok(window.sent));
    }
    for (i, &entry) in prior.iter().enumerate() {
        let selected = sent != u64::MAX && (sent % 8 + 1) % 8 == i as u64;
        assert!(window.recent[i] == if selected { (sent + 1, now) } else { entry });
    }
    kani::cover!(sent == 0 && result == Ok(1), "first reservation");
    kani::cover!(result == Ok(u64::MAX), "last reservation");
    kani::cover!(result.is_err(), "sequence exhausted");
    kani::cover!(
        sent == 7 && window.recent[0] != prior[0],
        "overwrite first slot"
    );
    kani::cover!(
        result.is_err() && prior[7].0 == u64::MAX,
        "preserve last slot"
    );
}

#[kani::proof]
fn r1_floor_preserves_highest_revision_and_conflicts() {
    let scope = any_scope();
    let sender: usize = kani::any();
    kani::assume(sender < scope.count && sender != scope.me);

    let initial = Floor::default();
    assert!(initial.row == Row::default() && !initial.conflict);
    let before = if kani::any() {
        initial
    } else {
        Floor {
            row: legal_row(scope.count, sender),
            conflict: kani::any(),
        }
    };
    // Direction::open has authenticated this sender and checked the row.
    let incoming = legal_row(scope.count, sender);
    let mut floor = before;
    let accepted = floor.accept(incoming);

    let older = incoming.rev < before.row.rev;
    let newer = incoming.rev > before.row.rev;
    let mismatch = incoming.rev == before.row.rev && incoming.mask != before.row.mask;
    let comparison = incoming.compare(before.row);
    assert!(comparison == if mismatch { Err(AUTH) } else { Ok(!older) });
    let expected_mask = if newer {
        incoming.mask
    } else {
        before.row.mask
    };
    assert!(floor.row.rev == before.row.rev.max(incoming.rev));
    assert!(floor.row.mask == expected_mask);
    assert!(floor.conflict == (!newer && (before.conflict || mismatch)));
    assert!(accepted == (newer || (incoming == before.row && !before.conflict)));

    kani::cover!(before.row.rev == 0 && accepted, "first floor");
    kani::cover!(!before.conflict && older && !accepted, "stale row");
    kani::cover!(incoming == before.row && accepted, "consistent replay");
    kani::cover!(
        !before.conflict && mismatch && floor.conflict,
        "enter conflict"
    );
    kani::cover!(
        before.conflict && incoming == before.row && floor.conflict,
        "same row cannot clear conflict"
    );
    kani::cover!(
        before.conflict && older && floor.conflict,
        "older row cannot clear conflict"
    );
    kani::cover!(
        before.conflict && newer && accepted,
        "higher revision clears conflict"
    );
    kani::cover!(
        before.row.rev == u64::MAX && mismatch && floor.conflict,
        "conflict at maximum"
    );
}

// Row::set consumes a copy. Check the actual writes through the owner too.
#[kani::proof]
#[kani::unwind(49)]
fn r1_ledger_commits_only_successful_writes() {
    let scope = any_scope();
    let me = scope.me;
    let id = [1; 32];
    let live: bool = kani::any();
    let baseline = live || kani::any();
    let changed = !live && baseline && kani::any();
    let prior = if changed {
        let other = any_scope();
        kani::assume(other != scope);
        other
    } else {
        scope
    };
    let issued = legal_row(prior.count, prior.me);
    let visible = legal_row(prior.count, prior.me);
    let local = if kani::any() {
        Row::default()
    } else {
        legal_row(scope.count, me)
    };
    let current = if baseline {
        let mut rows = Vec::from([Floor::default(); room::MAX_ROOM_MEMBERS]);
        rows.truncate(prior.count);
        rows[prior.me].row = visible;
        Some(Baseline {
            scope: prior,
            rows,
            issued,
        })
    } else {
        None
    };
    let mut ledger = Ledger {
        current,
        // This path only reads the active round ID. No key material is needed.
        active: live.then(|| Active {
            id,
            peers: Vec::new(),
        }),
        next: None,
    };
    if !live {
        ledger.prepare(id, scope, 1);
        let proposal = ledger.next.as_mut().unwrap();
        assert!(proposal.local == Row::default());
        proposal.local = local;
    }

    let mask = kani::any();
    let source = if baseline && !changed { issued } else { local };
    let update = source.set(mask, scope.allowed(me));
    let result = ledger.set(id, mask, 0);
    assert!(result == update.map(|row| row.rev));
    if baseline {
        let current = ledger.current.as_ref().unwrap();
        assert!(
            current.issued
                == if changed {
                    issued
                } else {
                    update.unwrap_or(issued)
                }
        );
        let published = if live {
            update.unwrap_or(visible)
        } else {
            visible
        };
        assert!(current.scope == prior && current.rows[prior.me].row == published);
    }
    if !live {
        assert!(ledger.next.as_ref().unwrap().local == update.unwrap_or(local));
    }
    kani::cover!(live && result.is_ok(), "publish local row");
    kani::cover!(live && result.is_err(), "preserve published row");
    kani::cover!(!baseline && result.is_ok(), "set proposal");
    kani::cover!(!baseline && result.is_err(), "preserve proposal");
    kani::cover!(
        !live && baseline && !changed && result.is_ok(),
        "reserve without publishing"
    );
    kani::cover!(
        !live && baseline && !changed && result.is_err(),
        "preserve shared revision"
    );
    kani::cover!(
        changed && prior.count + 1 == scope.count && result.is_ok(),
        "add"
    );
    kani::cover!(
        changed && prior.count > scope.count && result.is_ok(),
        "shrink"
    );
    kani::cover!(
        changed && prior.count == scope.count && result.is_err(),
        "reject on new roster"
    );

    // Exclude recursive CBOR drop glue for the empty peer list.
    let _active = std::mem::ManuallyDrop::new(ledger.active);
}
