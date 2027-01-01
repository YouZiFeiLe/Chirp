//! V2. TLC and the real C boundary share the same interruption matrix.
use super::*;
use std::collections::BTreeMap;

// Frame number, initial next and live gaps, committed next and live gaps.
type Layout = (u32, u32, Vec<u32>, u32, Vec<u32>);
const ACTIVE: Id = [8; 32];
const TRACES: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../../verification/mls/delivery-traces.json"
));

fn interrupt(binding: &Arc<Binding>, cut: &str, hits: u32) {
    let at = match (binding.tx(), cut) {
        (_, "pass") => return,
        (true, "before") => 2,
        (true, "after") => 3,
        (true, "ffi") => 4,
        (false, "between") => 3,
        (false, "before") => 4,
        (false, "sample" | "deadline" | "late" | "activeLive" | "activeEnd") => 5,
        (false, "after") => 6,
        (false, "ffi") => 7,
        _ => panic!("unknown interruption"),
    };
    let b = binding.clone();
    let action: Box<dyn FnOnce()> = match cut {
        "deadline" => Box::new(move || TIME.set(if hits == 1 { 3 * SECOND } else { SECOND })),
        "late" => Box::new(|| TIME.set(500 * MS)),
        "activeLive" => Box::new(|| TIME.set(TIME.get() + 249 * MS)),
        "activeEnd" => Box::new(|| TIME.set(TIME.get() + 250 * MS)),
        _ => Box::new(move || b.cancel()),
    };
    ON_READ.set(Some((at, action)));
}

fn deliver(binding: &Binding, input: &[u8], code: u32, output: u32) -> Receipt {
    let mut out = [0xa5; 40];
    let mut written = usize::MAX;
    let mut receipt = Receipt {
        generation: u64::MAX,
        until: u64::MAX,
    };
    let captured = if binding.tx() { &ROUND } else { ptr::null() };
    // SAFETY: binding and input are live and all output buffers are disjoint.
    let result = unsafe {
        chirp_voice_frame(
            binding,
            captured,
            input.as_ptr(),
            input.len(),
            out.as_mut_ptr(),
            out.len(),
            &mut written,
            &mut receipt,
        )
    };
    assert!(ON_READ.take().is_none(), "interruption was never reached");
    assert_eq!(result, code as i32);
    assert_eq!(output == 0, code != 0);
    if output == 0 {
        assert_eq!((written, receipt.generation, receipt.until), (0, 0, 0));
    } else {
        assert!(binding.valid(receipt));
        if binding.tx() {
            assert_eq!(written, 33);
            assert!(out[19..21] == [0, 0]);
        } else {
            assert_eq!(written, P.len());
            assert!(out[..written] == P);
        }
    }
    assert!(out[written..].iter().all(|&b| b == 0xa5));
    receipt
}

fn receive(
    hits: u32,
    cut: &str,
    shape: &str,
    layout: &Layout,
    [code, spent, output, charge]: [u32; 4],
) {
    let (tx, rx) = pair();
    let s = &rx.session;
    // Synthetic contexts only. Match neither, current, previous, or both.
    s.activate(
        round(B, ACTIVE, if hits == 3 { 3 } else { 4 }),
        Some(ROUND),
        SECOND,
    )
    .unwrap();
    let start_ms = if shape == "cleanup" { 500 } else { 0 };
    // Ordinary op 65 can end the active permit before the previous source's
    // one-second grace. Start both boundary cases with 250 ms still available.
    let active_ms = if matches!(cut, "activeLive" | "activeEnd") {
        start_ms + 250
    } else {
        3000
    };
    let (ticket, _) = begin(s, ACTIVE);
    s.finish(ACTIVE, ticket, active_ms, 1000, &V::Array(vec![V::Null]))
        .unwrap();
    if hits < 2 {
        tx.session
            .activate(
                round(A, ACTIVE, if hits == 1 { 4 } else { 5 }),
                Some(ROUND),
                SECOND,
            )
            .unwrap();
        grant(&tx.session, ACTIVE);
    }
    let (i, start, ref initial, advanced, ref retained) = *layout;
    for _ in 0..i {
        send(&tx);
    }
    let wire = send(&tx);
    if start > 0 {
        let book = s.book.read().unwrap();
        for r in [&book.active, &book.old] {
            let mut rx = r.as_ref().unwrap().rx[&A].lock().unwrap();
            assert!(rx.tree.progress(start, 0));
        }
    }
    TIME.set(start_ms * MS);
    interrupt(&rx, cut, hits);
    let receipt = deliver(&rx, &wire, code, output);
    if output != 0 {
        let (id, end) = if output == 1 {
            (ACTIVE, active_ms * MS)
        } else {
            (ROUND, SECOND.min(active_ms * MS))
        };
        assert_eq!(source(&*rx, receipt), (0, id, (end - TIME.get()) / MS));
    }
    {
        let book = s.book.read().unwrap();
        for (index, r) in [(1, &book.active), (2, &book.old)] {
            let guard = r.as_ref().unwrap().rx[&A].lock().unwrap();
            assert!(guard.plain.iter().all(|&byte| byte == 0));
            assert_eq!(guard.failures, if index == 1 { charge } else { 0 });
            let tree = &guard.tree;
            let (next, gaps) = if spent == index {
                (advanced, retained)
            } else {
                (start, initial)
            };
            assert_eq!(
                tree.next, next,
                "mask {hits} {cut} {shape} direction {index}"
            );
            let slots = tree.inspect();
            if shape == "cleanup" {
                // A cancellation between the two trials leaves the previous
                // round untouched. Every visited direction prunes its gaps,
                // even if authentication subsequently fails.
                let unvisited = cut == "between" && index == 2;
                let pending: Vec<_> = (0..start)
                    .filter(|_| unvisited)
                    .map(|k| (k, 500 * MS))
                    .collect();
                assert_eq!(slots, pending, "cleanup {hits} {cut} direction {index}");
            }
            let live: Vec<_> = slots.into_iter().filter(|&(_, d)| d > TIME.get()).collect();
            // A jump creates its gaps at commit. Pre-existing gaps keep
            // the deadline set by the progress report at t = 0.
            let until = if shape == "jump" {
                TIME.get() + 500 * MS
            } else {
                500 * MS
            };
            let expected: Vec<_> = gaps
                .iter()
                .filter(|_| TIME.get() < until)
                .map(|&k| (k, until))
                .collect();
            assert_eq!(
                live, expected,
                "mask {hits} {cut} {shape} direction {index}"
            );
        }
    }
    if matches!(hits, 1 | 2) && !matches!(cut, "deadline" | "late" | "activeEnd") {
        let rebound = s.bind(A, false).unwrap();
        let mut plain = [0; 3];
        assert_eq!(rebound.process(&wire, &mut plain).is_ok(), spent == 0);
        assert!(plain == if spent == 0 { P } else { [0; 3] });
    }
}

#[test]
fn shared_delivery_matrix() {
    let mut corpus: serde_json::Value = serde_json::from_str(TRACES).unwrap();
    let shapes: BTreeMap<String, Layout> = serde_json::from_value(corpus["shapes"].take()).unwrap();
    let order = ["next", "jump", "late", "cleanup"];
    assert_eq!(shapes.len(), order.len());
    let rows: Vec<(String, u32, String, [u32; 4])> =
        serde_json::from_value(corpus["cases"].take()).unwrap();
    let mut cases = 0;
    for (op, hits, cut, want) in rows {
        let cut = cut.as_str();
        match op.as_str() {
            "rx" => {
                // Try the minimal first-frame case before larger setups.
                for shape in order {
                    if cut != "late" || shape == "late" {
                        receive(hits, cut, shape, &shapes[shape], want);
                        cases += 1;
                    }
                }
            }
            "tx" => {
                let (tx, _) = pair();
                let [code, spent, output, charge] = want;
                assert_eq!((hits, charge), (0, 0));
                interrupt(&tx, cut, hits);
                deliver(&tx, &P, code, output);
                assert_eq!(next(&tx.session), spent);
                let rebound = tx.session.bind(A, true).unwrap();
                assert!(send(&rebound)[19..21] == (spent as u16).to_be_bytes());
                cases += 1;
            }
            _ => panic!("unknown operation"),
        }
    }
    assert_eq!(cases, 86);
}

#[test]
fn display_does_not_authorize_media() {
    let (tx, rx) = pair();
    let packet = send(&tx);
    let s = &rx.session;
    s.intent(false, false).unwrap();
    // Both fresh reports echo the same packet originally sent at t = 0.
    for (seq, state) in [(1, 4), (2, 1)] {
        TIME.set((seq - 1) * SECOND);
        let (ticket, _) = begin(s, ROUND);
        assert_eq!(
            finish_one(s, ticket, 3000, &incoming(seq, 1, seq as u32, state)),
            V::Array(vec![state.into(), 3000.into()])
        );
        assert!(!rx.permitted());
        deliver(&rx, &packet, Failure::Denied as u32, 0);
    }
    for t in [2, 4] {
        TIME.set(t * SECOND);
        grant(s, ROUND);
    }
    TIME.set(5 * SECOND);
    let (ticket, _) = begin(s, ROUND);
    assert_eq!(finish_one(s, ticket, 3000, &incoming(3, 1, 40, 2)), V::Null);
    {
        let book = s.book.read().unwrap();
        let guard = book.active.as_ref().unwrap().rx[&A].lock().unwrap();
        assert_eq!(guard.tree.next, 40);
        assert_eq!(
            guard.tree.inspect(),
            (8..40).map(|k| (k, 5500 * MS)).collect::<Vec<_>>()
        );
    }
    assert!(!rx.permitted());
    s.intent(true, true).unwrap();
    assert!(rx.permitted());
    deliver(&rx, &packet, Failure::Stale as u32, 0);
}
