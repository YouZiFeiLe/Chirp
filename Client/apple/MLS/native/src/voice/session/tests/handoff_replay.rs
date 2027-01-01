//! A2. Check the same receipt across the frame ABI and the final host check.
use super::*;
use std::{
    sync::mpsc,
    time::{Duration, Instant},
};

const SECOND_ROUND: Id = [8; 32];

fn renew(session: &Session, id: Id, ttl: u64) {
    let (ticket, _) = begin(session, id);
    session
        .finish(id, ticket, ttl, 1000, &V::Array(vec![V::Null]))
        .unwrap();
}

#[test]
fn previous_frame_keeps_the_active_limit_at_issue() {
    let (tx, rx) = pair();
    let s = &rx.session;
    s.activate(round(B, SECOND_ROUND, 4), Some(ROUND), SECOND)
        .unwrap();
    renew(s, SECOND_ROUND, 250);
    let packet = send(&tx);
    let (_, receipt) = rx.process(&packet, &mut [0; 3]).unwrap();
    assert_eq!(source(&*rx, receipt), (0, ROUND, 250));
    TIME.set(100 * MS);
    grant(s, SECOND_ROUND);
    assert_eq!(source(&*rx, receipt), (0, ROUND, 150));
    TIME.set(250 * MS);
    assert_eq!(source(&*rx, receipt), (2, [0; 32], 0));
    // The old direction still has grace for a different, newly received frame.
    let (_, newer) = rx.process(&send(&tx), &mut [0; 3]).unwrap();
    assert_eq!(source(&*rx, newer), (0, ROUND, 750));
}

#[test]
fn every_receipt_keeps_only_the_cuts_since_its_issue() {
    let (tx, rx) = pair();
    let s = &rx.session;
    s.activate(round(B, SECOND_ROUND, 4), Some(ROUND), SECOND)
        .unwrap();
    grant(s, SECOND_ROUND);
    let receive = || rx.process(&send(&tx), &mut [0; 3]).unwrap().1;
    let first = receive();
    renew(s, SECOND_ROUND, 250);
    assert_eq!(source(&*rx, first), (0, ROUND, 250));
    TIME.set(100 * MS);
    grant(s, SECOND_ROUND);
    let second = receive();
    assert_eq!(source(&*rx, first), (0, ROUND, 150));
    assert_eq!(source(&*rx, second), (0, ROUND, 900));

    // A later cut may be looser than the first, or stricter than both.
    renew(s, SECOND_ROUND, 300);
    TIME.set(200 * MS);
    grant(s, SECOND_ROUND);
    let third = receive();
    assert_eq!(source(&*rx, first), (0, ROUND, 50));
    assert_eq!(source(&*rx, second), (0, ROUND, 200));
    assert_eq!(source(&*rx, third), (0, ROUND, 800));
    renew(s, SECOND_ROUND, 30);
    grant(s, SECOND_ROUND);
    for receipt in [first, second, third] {
        assert_eq!(source(&*rx, receipt), (0, ROUND, 30));
    }
    TIME.set(230 * MS);
    for receipt in [first, second, third] {
        assert_eq!(source(&*rx, receipt), (2, [0; 32], 0));
    }
    assert_eq!(source(&*rx, receive()), (0, ROUND, 770));
}

#[test]
fn shortened_receipts_cannot_survive_eviction_or_invalidation() {
    let (tx, rx) = pair();
    let s = &rx.session;
    let receive = || rx.process(&send(&tx), &mut [0; 3]).unwrap().1;
    let first = receive();
    let denied = (2, [0; 32], 0);
    let token = rx.generation().unwrap();
    for _ in 0..RECEIPT_HISTORY {
        renew(s, ROUND, 250);
        grant(s, ROUND);
        assert_eq!(source(&*rx, first), (0, ROUND, 250));
    }
    let last = receive();
    renew(s, ROUND, 500);
    grant(s, ROUND);
    assert_eq!(rx.generation().unwrap(), token);
    assert_eq!(source(&*rx, first), denied);
    assert_eq!(source(&*rx, last), (0, ROUND, 500));
    assert_eq!(source(&*rx, receive()), (0, ROUND, 3000));
    s.intent(true, true).unwrap();
    assert_eq!(source(&*rx, last), denied);
    let latest = receive();
    renew(s, ROUND, 200);
    let other = s.bind(A, false).unwrap();
    assert_eq!(source(&*rx, latest), denied);
    assert_eq!(source(&*other, latest), denied);
}

const CORPUS: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../../verification/mls/handoff-traces.json"
));
const NEW_PEER: Id = [6; 32];
type Expected = [i64; 7];

fn setup(mode: &str) -> (Arc<Binding>, Vec<u8>, Option<Id>) {
    let (tx, rx) = pair();
    let s = &rx.session;
    if !matches!(mode, "tx" | "rx") {
        let mut second = round(B, SECOND_ROUND, 4);
        if mode == "newPeer" {
            second.add(
                NEW_PEER,
                &NEW_PEER,
                Some(Pair {
                    send: Zeroizing::new(B),
                    recv: Zeroizing::new(NEW_PEER),
                }),
            );
        }
        s.activate(second, Some(ROUND), SECOND).unwrap();
        match mode {
            "current" => {
                tx.session
                    .activate(round(A, SECOND_ROUND, 4), Some(ROUND), SECOND)
                    .unwrap();
                grant(&tx.session, SECOND_ROUND);
                grant(s, SECOND_ROUND);
            }
            "old" | "staleTx" => grant(s, SECOND_ROUND),
            "short" => renew(s, SECOND_ROUND, 250),
            "gap" | "gapTx" | "newPeer" => (),
            _ => panic!("unknown mode {mode}"),
        }
    }
    match mode {
        "tx" | "staleTx" | "gapTx" => {
            let captured = if mode == "gapTx" { SECOND_ROUND } else { ROUND };
            (s.bind(B, true).unwrap(), P.to_vec(), Some(captured))
        }
        "newPeer" => (s.bind(NEW_PEER, false).unwrap(), send(&tx).to_vec(), None),
        _ => (rx, send(&tx).to_vec(), None),
    }
}

fn control(b: &Arc<Binding>, action: &str) {
    let s = &b.session;
    let current = s.book.read().unwrap().active.as_ref().unwrap().id;
    match action {
        "pass" => (),
        "renew" => grant(s, current),
        "shorten" => renew(s, current, 250),
        "auth" => {
            s.auth_begin().unwrap();
            s.auth_finish(2000).unwrap();
        }
        "switch" | "twice" => {
            let mut base = current;
            for _ in 0..if action == "twice" { 2 } else { 1 } {
                let id = [base[0] + 1; 32];
                s.activate(round(B, id, id[0] - 4), Some(base), TIME.get() + SECOND)
                    .unwrap();
                base = id;
            }
        }
        "suspend" | "stop" => s.suspend(current, action == "suspend").unwrap(),
        "stale" => assert!(s.suspend(ROUND, true).is_err()),
        "rebind" | "other" => {
            let tx = b.tx() == (action == "rebind");
            let entry = if tx { B } else { A };
            // SAFETY: the session and entry remain live. Consume the new
            // owned reference once, after the cross-binding check.
            let raw = unsafe { chirp_voice_bind(Arc::as_ptr(s), &entry, u8::from(tx)) };
            assert!(!raw.is_null());
            // SAFETY: bind returned one owned Arc reference.
            let replacement = unsafe { Arc::from_raw(raw) };
            assert!(replacement.generation().is_ok());
        }
        "mute" | "restore" => {
            // SAFETY: the binding keeps the session alive for both calls.
            assert_eq!(unsafe { chirp_voice_intent(&**s, 0, 0) }, 0);
            if action == "restore" {
                // SAFETY: same session, both flags are booleans.
                assert_eq!(unsafe { chirp_voice_intent(&**s, 1, 1) }, 0);
            }
        }
        // SAFETY: both the binding and its session are held by strong references.
        "unbind" => unsafe { chirp_voice_unbind(&**b) },
        // SAFETY: revoke does not consume the caller's strong reference.
        "revoke" => unsafe { chirp_voice_revoke(&**s) },
        _ => panic!("unknown control {action}"),
    }
}

fn progress(b: &Binding, previous: bool) -> u32 {
    let book = b.session.book.read().unwrap();
    let active = book.active.as_ref().unwrap();
    if b.tx() {
        return active.tx.as_ref().unwrap().lock().unwrap().next;
    }
    let source = if previous {
        book.old.as_ref().unwrap()
    } else {
        active
    };
    let rx = source.rx[&b.entry].lock().unwrap();
    assert!(rx.plain.iter().all(|v| *v == 0));
    rx.tree.next
}

// Microseconds in the corpus distinguish a sub-ms Rx denial from an expired
// receipt. A successful frame call still requires a separate host decision.
fn replay(mode: &str, cut: &str, event: &str, at: u64, done: u64, expected: Expected) {
    let label = format!("{mode}/{cut}/{event}@{at}/{done}");
    let (binding, input, captured) = setup(mode);
    let previous = matches!(mode, "old" | "gap" | "short");
    let hook = binding.clone();
    let mut writer = None;
    assert!(done >= at);
    match cut {
        "before" | "post" => {
            assert_eq!(at, 0);
            let commit = match mode {
                "tx" => 2,
                "old" => 5,
                "rx" | "gap" => 4,
                _ => unreachable!(),
            };
            let interrupt: Box<dyn FnOnce()> = match event {
                "unbind" => Box::new(move || control_unbind(&hook)),
                "announce" => {
                    let (start, wait) = mpsc::channel();
                    let s = binding.session.clone();
                    writer = Some(thread::spawn(move || {
                        wait.recv_timeout(Duration::from_secs(15)).unwrap();
                        // SAFETY: this thread owns a strong session reference.
                        unsafe { chirp_voice_intent(&*s, 0, 0) }
                    }));
                    Box::new(move || {
                        start.send(()).unwrap();
                        // change_round announces before waiting for the book
                        // writer. Only wait for that flag under this reader.
                        let started = Instant::now();
                        while !hook.session.changing.load(SeqCst) {
                            assert!(started.elapsed() < Duration::from_secs(15));
                            thread::yield_now();
                        }
                    })
                }
                _ => panic!("unknown interruption at {label}"),
            };
            ON_READ.set(Some((commit + usize::from(cut == "post"), interrupt)));
        }
        "ffi" | "afterShorten" => {
            // afterShorten cuts at the frame recheck and applies the
            // specified second control only after the ABI has returned.
            let cut_first = cut == "afterShorten";
            let action = event.to_owned();
            BEFORE_FRAME_RECHECK.set(Some(Box::new(move || {
                // The direction is still present even if the next writer
                // will remove the entire book.
                assert_eq!(progress(&hook, previous), 1);
                if cut_first {
                    control(&hook, "shorten");
                } else {
                    TIME.set(at * 1000);
                    control(&hook, &action);
                }
            })));
        }
        "host" | "start" => (),
        _ => panic!("unknown cut"),
    }
    let mut out = [0xa5; 40];
    let mut receipt = Receipt {
        generation: u64::MAX,
        until: u64::MAX,
    };
    let mut written = usize::MAX;
    // SAFETY: strong binding, disjoint input, optional capture ID, output,
    // count and receipt all outlive this synchronous call.
    let code = unsafe {
        chirp_voice_frame(
            &*binding,
            captured.as_ref().map_or(ptr::null(), ptr::from_ref),
            input.as_ptr(),
            input.len(),
            out.as_mut_ptr(),
            out.len(),
            &mut written,
            &mut receipt,
        )
    };
    assert!(ON_READ.take().is_none(), "missing sample at {label}");
    if let Some(worker) = writer {
        assert_eq!(worker.join().unwrap(), 0, "{label}");
    }
    assert!(
        BEFORE_FRAME_RECHECK.take().is_none(),
        "missing recheck at {label}"
    );
    let spent = if cut == "ffi" {
        1
    } else {
        progress(&binding, previous)
    };
    let mut actual = [
        i64::from(code),
        i64::from(spent),
        written as i64,
        -1,
        -1,
        0,
        0,
    ];
    assert!(out[written..].iter().all(|v| *v == 0xa5), "{label}");
    if code != 0 {
        assert_eq!(
            (written, receipt.generation, receipt.until),
            (0, 0, 0),
            "{label}"
        );
    } else {
        if binding.tx() {
            assert_eq!(written, P.len() + frame::EXTRA);
            assert!(out[19..21] == [0, 0]);
        } else {
            assert!(out[..written] == P);
        }
        if matches!(cut, "host" | "afterShorten") {
            TIME.set(at * 1000);
            control(&binding, event);
        }
        TIME.set(done * 1000);
        // SAFETY: original unmodified receipt and the same live binding.
        actual[3] = i64::from(unsafe { chirp_voice_valid(&*binding, receipt) });
        if !binding.tx() {
            let (status, from, ms) = source(&*binding, receipt);
            let number = match from {
                ROUND => 1,
                SECOND_ROUND => 2,
                _ if from == [0; 32] => 0,
                _ => panic!("unexpected source at {label}"),
            };
            actual[4..].copy_from_slice(&[i64::from(status), number, ms as i64]);
            assert_eq!(source(&*binding, receipt), (status, from, ms), "{label}");
        }
    }
    assert_eq!(actual, expected, "{label}");
}

fn control_unbind(binding: &Binding) {
    // Only the atomic unbind can run synchronously under the book reader.
    // SAFETY: the callback owns a strong reference through this call.
    unsafe { chirp_voice_unbind(binding) }
}

#[test]
fn shared_handoff_matrix() {
    let corpus: serde_json::Value = serde_json::from_str(CORPUS).unwrap();
    let drops = |name: &str| serde_json::from_value(corpus["drops"][name].clone()).unwrap();
    let mut count = 0;
    for mode in corpus["directions"].as_array().unwrap() {
        let mode = mode.as_str().unwrap();
        for event in corpus["during"].as_array().unwrap() {
            for cut in ["before", "post"] {
                replay(mode, cut, event.as_str().unwrap(), 0, 0, drops(cut));
                count += 1;
            }
        }
        for action in corpus["invalidate"].as_array().unwrap() {
            let action = action.as_str().unwrap();
            replay(mode, "ffi", action, 0, 0, drops("ffi"));
            let want = if mode == "tx" { "hostTx" } else { "hostRx" };
            replay(mode, "host", action, 0, 0, drops(want));
            count += 2;
        }
    }
    type Case = (String, String, String, u64, u64, Expected);
    let cases: Vec<Case> = serde_json::from_value(corpus["cases"].clone()).unwrap();
    for (mode, cut, event, at, done, expected) in cases {
        replay(&mode, &cut, &event, at, done, expected);
        count += 1;
    }
    assert_eq!(count, 126);
}

// Both readers have committed, but neither ABI call has validated its
// receipt or copied the result. A writer can now run without a timing race.
#[test]
fn two_callbacks_waiting_for_the_frame_recheck() {
    fn callback(
        binding: &Binding,
        input: &[u8],
        ready: mpsc::Sender<mpsc::Sender<u64>>,
        short: bool,
        success: bool,
    ) {
        TIME.set(0);
        BEFORE_FRAME_RECHECK.set(Some(Box::new(move || {
            let (go, wait) = mpsc::channel();
            ready.send(go).unwrap();
            TIME.set(wait.recv_timeout(Duration::from_secs(15)).unwrap());
        })));
        let round = if short { SECOND_ROUND } else { ROUND };
        let capture = if binding.tx() { &round } else { ptr::null() };
        let mut out = [0xa5; 33];
        let mut written = usize::MAX;
        let mut receipt = Receipt {
            generation: 1,
            until: 1,
        };
        // SAFETY: the scoped caller holds the binding. Input and capture ID
        // outlive the call, and each thread owns all of its output storage.
        let code = unsafe {
            chirp_voice_frame(
                binding,
                capture,
                input.as_ptr(),
                input.len(),
                out.as_mut_ptr(),
                out.len(),
                &mut written,
                &mut receipt,
            )
        };
        assert!(BEFORE_FRAME_RECHECK.take().is_none());
        assert_eq!(code, if success { 0 } else { 2 });
        assert!(out[written..].iter().all(|&byte| byte == 0xa5));
        if !success {
            assert_eq!((written, receipt.generation, receipt.until), (0, 0, 0));
        } else if binding.tx() {
            assert_eq!(written, 33);
            // SAFETY: original receipt and live binding from the same callback.
            assert_eq!(unsafe { chirp_voice_valid(binding, receipt) }, 1);
        } else {
            assert!(out[..written] == P);
            let left = if short { 150 } else { 3000 };
            assert_eq!(source(binding, receipt), (0, ROUND, left));
        }
    }

    for (mode, action, recheck, tx_ok, rx_ok) in [
        ("rx", "renew", 0, true, true),
        ("rx", "unbind", 0, true, false),
        ("rx", "rebind", 0, true, false),
        ("rx", "other", 0, false, true),
        ("rx", "restore", 0, false, false),
        ("rx", "suspend", 0, false, false),
        ("rx", "twice", 0, false, false),
        ("rx", "revoke", 0, false, false),
        // Previous RX and current TX share the 250 ms issue limit. A
        // renewal at 100 ms cannot postpone it for either in-flight frame.
        ("short", "renew", 100, true, true),
        ("short", "renew", 250, false, false),
    ] {
        let short = mode == "short";
        let (rx, packet, _) = setup(mode);
        let tx = rx.session.bind(B, true).unwrap();
        thread::scope(|scope| {
            let (ready, waiting) = mpsc::channel();
            let other = ready.clone();
            let (a, b) = (&*tx, &*rx);
            scope.spawn(move || callback(a, &P, ready, short, tx_ok));
            scope.spawn(move || callback(b, &packet, other, short, rx_ok));
            let checkpoint = || {
                waiting
                    .recv_timeout(Duration::from_secs(15))
                    .expect("frame recheck")
            };
            let both = [checkpoint(), checkpoint()];
            assert_eq!(
                (progress(&tx, false), progress(&rx, short)),
                (1, 1),
                "{action}"
            );
            if short {
                TIME.set(100 * MS);
            }
            control(&rx, action);
            for go in both {
                go.send(recheck * MS).unwrap();
            }
        });
    }
}
