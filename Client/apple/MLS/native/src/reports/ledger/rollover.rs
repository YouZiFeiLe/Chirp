//! R1. Use authenticated row fixtures at the ledger boundary. Observe the
//! actual CBOR returned by TRUST_VIEW, including a legal zero mask.
use super::*;

const MS: u64 = 1_000_000;
const OLD: Id = [5; 32];
const NEXT: Id = [6; 32];
const LOW: Row = Row { rev: 1, mask: 0 };
const FLOOR: Row = Row { rev: 2, mask: 2 };
const DIFFERENT: Row = Row { rev: 2, mask: 0 };
const HIGH: Row = Row { rev: 3, mask: 0 };

fn prepare(book: &mut Ledger, id: Id, row: Row, changed: bool) -> Prepared {
    let mut ready = Prepared::for_audio_test([2; 32], vec![[1; 32]], id);
    if changed {
        ready.scope.revision += 1;
        ready.scope.rh = [9; 48];
    }
    ready.verified.as_mut().unwrap().rows[0] = row;
    book.prepare(id, ready.scope, 120 * SECOND);
    book.set(id, 0, 0).unwrap();
    ready
}

fn view(book: &Ledger, id: Id, now: u64, rev: u64, mask: Option<u16>, ms: u64, label: &str) {
    let wire = decode(&book.view(id, now).unwrap()).unwrap();
    let [_, _, list] = fields(&wire).unwrap();
    let [peer, local] = fields(list).unwrap();
    assert_eq!(
        *peer,
        V::Array(vec![
            rev.into(),
            mask.map_or(V::Null, V::from),
            ms.into(),
            label.into(),
        ])
    );
    assert_eq!(
        *local,
        V::Array(vec![1.into(), 0.into(), 0.into(), "local".into()])
    );
}

fn base() -> Ledger {
    let mut book = Ledger::default();
    let ready = prepare(&mut book, OLD, LOW, false);
    book.activate(OLD, ready, 0, 120 * SECOND, None).unwrap();
    book
}

fn supplement(row: Row) -> Activation {
    Activation {
        base: OLD,
        host_until: u64::MAX,
        grant_until: 3 * SECOND,
        proof_until: SECOND,
        grace_until: 0,
        rows: vec![Some(rotation::Supplement {
            row,
            state: 0,
            sequence: 0,
        })],
    }
}

#[test]
fn activation_keeps_peer_order_across_the_local_row() {
    let prepare_pair = |book: &mut Ledger, id, last| {
        let mut ready = Prepared::for_audio_test([2; 32], vec![[1; 32], [3; 32]], id);
        ready.verified.as_mut().unwrap().rows[2] = last;
        book.prepare(id, ready.scope, 120 * SECOND);
        book.set(id, 0, 0).unwrap();
        ready
    };
    for supplied in 0..2 {
        let mut book = Ledger::default();
        let first = prepare_pair(&mut book, OLD, FLOOR);
        book.activate(OLD, first, 0, 120 * SECOND, None).unwrap();
        let mut rotation = supplement(HIGH);
        rotation.rows.insert(1 - supplied, None);

        // A conflict on the last mandatory row rejects the whole plan,
        // including a valid higher row for either direction.
        let bad = prepare_pair(&mut book, NEXT, DIFFERENT);
        assert_eq!(
            book.activate(NEXT, bad, 0, 3 * MS, Some((&rotation, SECOND))),
            Err(AUTH)
        );
        assert!(book.live(OLD) && !book.live(NEXT));
        let before = &book.current.as_ref().unwrap().rows;
        assert!(before[0].row == LOW && before[2].row == FLOOR);

        let good = prepare_pair(&mut book, NEXT, FLOOR);
        assert!(
            book.activate(NEXT, good, 0, 3 * MS, Some((&rotation, SECOND)))
                .unwrap()
        );
        assert!(book.live(NEXT) && book.next.is_none());
        let rows = &book.current.as_ref().unwrap().rows;
        assert!(rows[1].row == LOW);
        let peers = &book.active.as_ref().unwrap().peers;
        assert_eq!(peers.len(), 2);
        for (slot, (index, prior)) in [(0, LOW), (2, FLOOR)].into_iter().enumerate() {
            let peer = &peers[slot];
            let [_, to] = fields(&peer.keys.send.x).unwrap();
            assert_eq!(crate::id(to).unwrap(), [(index + 1) as u8; 32]);
            assert!(rows[index].row == if slot == supplied { HIGH } else { prior });
            assert_eq!(peer.window.until, 0);
            assert_eq!(
                peer.window.initial,
                if slot == supplied { 3 * MS } else { 0 }
            );
        }
    }
}

#[test]
fn mandatory_conflict_after_check_precedes_even_a_higher_supplement() {
    let mut book = base();
    let ready = prepare(&mut book, NEXT, DIFFERENT, false);
    book.check(NEXT, &ready, 0).unwrap();
    // An ordinary permit commits after op 72, before the activation writer.
    book.send(OLD, 0).unwrap();
    book.receive(vec![Some((FLOOR, 1, 1))], 0, 3 * SECOND)
        .unwrap();
    let newer = supplement(HIGH);
    assert_eq!(book.check(NEXT, &ready, 0), Err(AUTH));
    assert_eq!(
        book.activate(NEXT, ready, 0, 3 * SECOND, Some((&newer, SECOND))),
        Err(AUTH)
    );
    assert!(book.live(OLD) && !book.live(NEXT));
    view(&book, OLD, 0, 2, Some(2), 3000, "fresh");
}

#[test]
fn retirement_preserves_conflict_until_a_higher_row_or_new_membership() {
    for (changed, input, accepted, rev, mask, state) in [
        (false, LOW, true, 2, None, "conflict"),
        (false, FLOOR, true, 2, None, "conflict"),
        (false, DIFFERENT, false, 2, None, "conflict"),
        (false, HIGH, true, 3, Some(0), "fresh"),
        (true, LOW, true, 1, Some(0), "fresh"),
        (true, DIFFERENT, true, 2, Some(0), "fresh"),
    ] {
        let mut book = base();
        book.receive(vec![Some((FLOOR, 1, 0))], 0, 3 * SECOND)
            .unwrap();
        book.receive(vec![Some((DIFFERENT, 2, 0))], 0, 3 * SECOND)
            .unwrap();
        view(&book, OLD, 0, 2, None, 0, "conflict");
        book.retire();
        assert!(book.view(OLD, 0).is_err());
        let ready = prepare(&mut book, NEXT, input, changed);
        assert_eq!(book.check(NEXT, &ready, 0).is_ok(), accepted);
        let result = book.activate(NEXT, ready, 0, 3 * MS, None);
        if !accepted {
            assert_eq!(result, Err(AUTH));
            assert!(!book.live(NEXT));
            continue;
        }
        result.unwrap();
        view(
            &book,
            NEXT,
            2 * MS,
            rev,
            mask,
            u64::from(mask.is_some()),
            state,
        );
        let expired = if mask.is_some() {
            "pending"
        } else {
            "conflict"
        };
        for now in [2 * MS + 1, 3 * MS, 3 * MS + 1] {
            view(&book, NEXT, now, rev, None, 0, expired);
        }
    }
}

#[test]
fn supplement_conflict_hides_both_sources_and_recovery_needs_evidence() {
    let mut book = base();
    let ready = prepare(&mut book, NEXT, FLOOR, false);
    let decision = supplement(DIFFERENT);
    assert!(
        !book
            .activate(NEXT, ready, 0, 3 * SECOND, Some((&decision, SECOND)))
            .unwrap()
    );
    view(&book, NEXT, 0, 2, None, 0, "conflict");
    book.send(NEXT, 0).unwrap();
    for (seq, row) in [(1, LOW), (2, FLOOR)] {
        book.receive(vec![Some((row, seq, 1))], 0, 3 * SECOND)
            .unwrap();
        view(&book, NEXT, 0, 2, None, 0, "conflict");
    }
    book.receive(vec![Some((HIGH, 3, 0))], 0, 3 * SECOND)
        .unwrap();
    view(&book, NEXT, 0, 3, None, 0, "pending");
    book.receive(vec![Some((HIGH, 4, 1))], 0, 3 * SECOND)
        .unwrap();
    view(&book, NEXT, 0, 3, Some(0), 3000, "fresh");
    view(&book, NEXT, 3 * SECOND, 3, None, 0, "pending");
}
