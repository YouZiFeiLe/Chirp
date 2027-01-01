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
            key: Box::new(Zeroizing::new([0; 32])),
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

// R1. The same mandatory check is used by VERIFY_READY, TRUST_CHECK and
// activation. The peer may have advanced since the snapshot was authenticated.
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
    let local = Row { rev: 1, mask: 2 };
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
                    row: local,
                    conflict: false,
                },
                peer,
            ],
            issued: local,
        }),
        active: None,
        next: None,
    };
    ledger.prepare(id, scope, 120 * SECOND);
    ledger.set(id, 2, 0).unwrap();
    let direction = || Direction {
        key: Box::new(Zeroizing::new([0; 32])),
        x: V::Null,
    };
    // merge only counts the directions. Keep their recursive CBOR drop glue
    // and key destruction outside this harness.
    let mut ready = std::mem::ManuallyDrop::new(Prepared::new(scope, 0));
    ready.active.push(Directions {
        send: direction(),
        recv: direction(),
    });
    ready.verified = Some(Snapshot {
        inbound: [0; 48],
        rows: vec![local, incoming],
    });
    let result = ledger.merge(id, &ready, 0);
    let clash = same && incoming.rev == peer.row.rev && incoming.mask != peer.row.mask;
    assert!(matches!(result, Err(AUTH)) == clash);
    if !clash {
        let (merged, deadlines) = result.unwrap();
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
    }
    let original = ledger.current.as_ref().unwrap().rows[1];
    assert!(original.row == peer.row && original.conflict == peer.conflict);
    kani::cover!(clash && !peer.conflict, "mandatory conflict");
    let _empty = std::mem::ManuallyDrop::new(ledger.active);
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
    let result = window.reserve(now);

    if sent == u64::MAX {
        assert!(result == Err(STATE));
        assert!(window.sent == sent);
    } else {
        assert!(u128::from(window.sent) == u128::from(sent) + 1);
        assert!(result == Ok(window.sent));
    }
    kani::cover!(sent == 0 && result == Ok(1), "first reservation");
    kani::cover!(result == Ok(u64::MAX), "last reservation");
    kani::cover!(result.is_err(), "sequence exhausted");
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
    let issued = legal_row(scope.count, me);
    let visible = legal_row(scope.count, me);
    let local = if kani::any() {
        Row::default()
    } else {
        legal_row(scope.count, me)
    };
    let current = if baseline {
        let mut rows = Vec::from([Floor::default(); room::MAX_ROOM_MEMBERS]);
        rows.truncate(scope.count);
        rows[me].row = visible;
        Some(Baseline {
            scope,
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
    let source = if baseline { issued } else { local };
    let update = source.set(mask, scope.allowed(me));
    let result = ledger.set(id, mask, 0);
    assert!(result == update.map(|row| row.rev));
    if baseline {
        let current = ledger.current.as_ref().unwrap();
        assert!(current.issued == update.unwrap_or(issued));
        let published = if live {
            update.unwrap_or(visible)
        } else {
            visible
        };
        assert!(current.rows[me].row == published);
    }
    if !live {
        assert!(ledger.next.as_ref().unwrap().local == update.unwrap_or(local));
    }
    kani::cover!(live && result.is_ok(), "publish local row");
    kani::cover!(live && result.is_err(), "preserve published row");
    kani::cover!(!baseline && result.is_ok(), "set proposal");
    kani::cover!(!baseline && result.is_err(), "preserve proposal");
    kani::cover!(
        !live && baseline && result.is_ok(),
        "reserve without publishing"
    );
    kani::cover!(
        !live && baseline && result.is_err(),
        "preserve shared revision"
    );

    // Exclude recursive CBOR drop glue for the empty peer list.
    let _active = std::mem::ManuallyDrop::new(ledger.active);
}
