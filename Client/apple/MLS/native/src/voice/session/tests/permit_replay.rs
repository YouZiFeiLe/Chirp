//! P1. TLC reads the same synthetic traces. Never log the generated tickets.
use super::*;
use crate::tests::control_call as call;
use serde_json::Value as Json;

const TRACES: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../../verification/mls/permit-traces.json"
));

fn setup(auth: u64) -> (Arc<Session>, ChirpMLSContext) {
    TIME.set(0);
    let mut room = room::Room::new("permit", [91; 32], B, crate::tests::device(22)).unwrap();
    let s = Session::new(B, clock);
    room.media = s.clone();
    let mut ctx = crate::ffi::without_expiry_worker(room);
    assert_eq!(call(&mut ctx, 66, &[]).0, 0);
    assert_eq!(call(&mut ctx, 67, &[&auth.to_be_bytes()]).0, 0);
    s.intent(true, true).unwrap();
    (s, ctx)
}

fn number(id: Id) -> u64 {
    match id {
        id if id == [0; 32] => 0,
        ROUND => 1,
        id if id == [8; 32] => 2,
        _ => panic!("unknown synthetic round"),
    }
}

fn u(v: &Json) -> u64 {
    v.as_u64().unwrap()
}

fn trace_round(step: &Json) -> Id {
    match u(&step["round"]) {
        1 => ROUND,
        2 => [8; 32],
        _ => panic!("unknown synthetic round"),
    }
}

fn request(ctx: &mut ChirpMLSContext, step: &Json, tickets: &mut Vec<(Id, u64)>) -> i32 {
    let state = u8::try_from(step["state"].as_u64().unwrap_or(0)).unwrap();
    let (code, data) = call(ctx, 64, &[&trace_round(step), &[state]]);
    if code == 0 {
        let v = decode(&data).unwrap();
        let [ticket, audio, trust] = fields(&v).unwrap();
        let token = id(ticket).unwrap();
        assert!(!tickets.iter().any(|(t, _)| t == &token));
        tickets.push((token, TIME.get()));
        let [packet] = fields(audio).unwrap();
        let media = ctx.media().unwrap();
        let book = media.book.read().unwrap();
        if book.active.as_ref().unwrap().grant.is_some() {
            assert_eq!(bytes(packet).unwrap().len(), 37);
        } else {
            assert!(matches!(packet, V::Null));
        }
        assert_eq!(bytes(&fields::<1>(trust).unwrap()[0]).unwrap().len(), 42);
    }
    code
}

fn response(ctx: &mut ChirpMLSContext, step: &Json, token: Id) -> i32 {
    let media = ctx.media().unwrap();
    let before = *media.last.lock().unwrap();
    let missing = array([V::Null]);
    let bad_cbor = step["op"] == "decode";
    let audio: &[u8] = if bad_cbor { &[0xff] } else { &missing };
    let ttl = if bad_cbor { 3000 } else { u(&step["ttl"]) };
    let refresh = step["refresh"].as_u64().unwrap_or(1000);
    let done = step["done"].as_u64().map(|ms| ms * MS);
    if let Some(done) = done {
        assert!(done >= TIME.get());
        ON_READ.set(Some((3, Box::new(move || TIME.set(done)))));
    }
    let (code, data) = call(
        ctx,
        65,
        &[
            &trace_round(step),
            &token,
            &ttl.to_be_bytes(),
            &refresh.to_be_bytes(),
            audio,
            &missing,
        ],
    );
    assert!(ON_READ.take().is_none(), "missing final sample");
    if bad_cbor {
        // The FFI cancellation preceded finish_permit, even for a stale ticket.
        assert_eq!(*media.last.lock().unwrap(), before);
    }
    if let Some(done) = done {
        assert_eq!(*media.last.lock().unwrap(), done);
    }
    if code == 0 {
        assert!(done.is_some());
        assert_eq!(
            data,
            array([V::Array(vec![V::Null]), V::Bool(false), V::Array(vec![])])
        );
    }
    code
}

fn check_book(s: &Session, tickets: &[(Id, u64)], code: i32, expected: &Json, label: &str) {
    let deadline = |ms: &Json| (u(ms) != 0).then(|| u(ms) * MS);
    let book = s.book.read().unwrap();
    let active = book.active.as_ref();
    let current = u(&expected[2]) as usize;
    let wanted = (current != 0).then(|| tickets[current - 1]);
    assert_eq!(expected[0].as_i64().unwrap(), i64::from(code), "{label}");
    assert_eq!(
        active.map_or(0, |r| number(r.id)),
        u(&expected[1]),
        "{label}"
    );
    assert!(book.ticket == wanted, "ticket or anchor at {label}");
    assert_eq!(
        active.and_then(|r| r.grant),
        deadline(&expected[3]),
        "{label}"
    );
    assert_eq!(
        book.old.as_ref().map(MediaRound::deadline),
        deadline(&expected[4]),
        "{label}"
    );
    assert_eq!(book.auth, u(&expected[5]) * MS, "{label}");
    assert_eq!(s.closed.load(SeqCst), book.auth == 0, "{label}");
}

#[test]
fn shared_traces() {
    let data: Json = serde_json::from_str(TRACES).unwrap();
    let (sender, _) = pair();
    let late = send(&sender);
    let cases = data["cases"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        let (s, mut ctx) = setup(u(&data["auth"]));
        let mut tickets = vec![];
        let mut pending = None;
        let steps = case["steps"].as_array().unwrap();
        assert!(!steps.is_empty());
        for (index, step) in steps.iter().enumerate() {
            let label = format!("{} step {}", case["name"], index + 1);
            let at = u(&step["at"]) * MS;
            assert!(at >= TIME.get(), "{label}");
            TIME.set(at);
            let code = match step["op"].as_str().unwrap() {
                "activate" => {
                    let id = trace_round(step);
                    let first = id == ROUND;
                    let mut r = round(B, id, if first { 3 } else { 4 });
                    r.set_hard_for_test(u(&data["hard"]) * MS);
                    s.activate(
                        r,
                        (!first).then_some(ROUND),
                        if first { 0 } else { at + SECOND },
                    )
                    .unwrap();
                    0
                }
                "begin" => request(&mut ctx, step, &mut tickets),
                "finish" | "decode" => {
                    let token = tickets[u(&step["ticket"]) as usize - 1].0;
                    response(&mut ctx, step, token)
                }
                "authBegin" => {
                    let code = call(&mut ctx, 66, &[]).0;
                    assert_eq!(s.book.read().unwrap().auth_start, Some(at));
                    code
                }
                "authFinish" => call(&mut ctx, 67, &[&u(&step["ms"]).to_be_bytes()]).0,
                "sweep" => match s.expire() {
                    Ok(_) => 0,
                    Err(STATE) => -1,
                    Err(e) => panic!("unexpected sweep error at {label}: {e}"),
                },
                "suspend" => call(&mut ctx, 69, &[&trace_round(step), &[0]]).0,
                "revoke" => {
                    // SAFETY: the session stays alive for the call.
                    unsafe { chirp_voice_revoke(&*s) };
                    0
                }
                "capture" => {
                    assert!(pending.is_none() && trace_round(step) == ROUND);
                    let rx = s.bind(A, false).unwrap();
                    let (_, receipt) = rx.process(&late, &mut [0; 3]).unwrap();
                    pending = Some((rx, receipt));
                    0
                }
                "check" => {
                    let (rx, receipt) = pending.as_ref().unwrap();
                    let (code, from, left) = source(&**rx, *receipt);
                    assert_eq!(
                        step["source"],
                        serde_json::json!([number(from), left]),
                        "{label}"
                    );
                    code
                }
                _ => panic!("unknown op at {label}"),
            };
            check_book(&s, &tickets, code, &step["expect"], &label);
        }
    }
}

#[test]
fn last_admissible_sample_reaches_commit() {
    TIME.set(0);
    let s = Session::new(B, clock);
    let mut r = round(B, ROUND, 3);
    let limit = u64::MAX - 121 * SECOND;
    r.set_hard_for_test(limit + 120 * SECOND);
    TIME.set(limit);
    s.auth_begin().unwrap();
    s.auth_finish(121_000).unwrap();
    s.activate(r, None, 0).unwrap();
    grant(&s, ROUND);
    let book = s.book.read().unwrap();
    assert_eq!(book.auth, u64::MAX);
    assert_eq!(
        book.active.as_ref().unwrap().grant,
        Some(limit + 3 * SECOND)
    );
}

#[test]
fn commit_and_display_nanoseconds() {
    for (start, ttl, boundary) in [(1900, 3000, 3000), (500, 1000, 1500)] {
        let limit = boundary * MS;
        for read in [2, 3] {
            for done in [limit - 1, limit, limit + 1] {
                let s = host(B);
                grant(&s, ROUND);
                TIME.set(start * MS);
                let (token, _) = begin(&s, ROUND);
                TIME.set(limit - 2);
                ON_READ.set(Some((read, Box::new(move || TIME.set(done)))));
                let result = s.finish(ROUND, token, ttl, 1000, &V::Array(vec![V::Null]));
                assert!(ON_READ.take().is_none());
                let book = s.book.read().unwrap();
                assert!(book.ticket.is_none());
                let grant = book.active.as_ref().and_then(|r| r.grant);
                if done < limit {
                    assert!(result.is_ok());
                    assert_eq!(grant, Some((start + ttl) * MS));
                } else {
                    assert_eq!(result, Err(STATE));
                    if done >= 3000 * MS {
                        assert!(book.active.is_none());
                    } else {
                        assert_eq!(grant, Some(3000 * MS));
                    }
                }
            }
        }
    }

    for left in [MS - 1, MS, MS + 1, 2 * MS - 1] {
        let s = host(B);
        grant(&s, ROUND);
        let (ticket, _) = begin(&s, ROUND);
        ON_READ.set(Some((3, Box::new(move || TIME.set(SECOND - left)))));
        let value = finish_one(&s, ticket, 1000, &incoming(1, 1, 1, 4));
        assert!(ON_READ.take().is_none());
        assert_eq!(
            value,
            if left < MS {
                V::Null
            } else {
                V::Array(vec![4.into(), 1.into()])
            }
        );
    }
}

#[test]
fn rejected_short_permit_does_not_apply_audio() {
    for packet in [incoming(2, 2, 40, 3), V::Array(vec![V::Null])] {
        let (tx, rx) = pair();
        let s = &rx.session;
        let first = send(&tx);
        let local = s.bind(B, true).unwrap();
        let (_, held) = local.process(&P, &mut [0; 33]).unwrap();
        let (ticket, _) = begin(s, ROUND);
        TIME.set(100 * MS);
        assert_eq!(
            finish_one(s, ticket, 3000, &incoming(1, 1, 1, 4)),
            V::Array(vec![4.into(), 2900.into()])
        );
        let (ticket, _) = begin(s, ROUND);
        TIME.set(400 * MS - 1);
        ON_READ.set(Some((3, Box::new(|| TIME.set(400 * MS)))));
        assert_eq!(s.finish(ROUND, ticket, 300, 1000, &packet), Err(STATE));
        assert!(ON_READ.take().is_none());
        assert!(local.valid(held));
        {
            let book = s.book.read().unwrap();
            assert!(book.ticket.is_none());
            let active = book.active.as_ref().unwrap();
            assert_eq!(active.grant, Some(3000 * MS));
            let direction = active.rx[&A].lock().unwrap();
            let fresh = &direction.channel.as_ref().unwrap().fresh;
            assert_eq!(fresh.received, 1);
            assert_eq!(fresh.display(), Some((4, 3000 * MS)));
            assert_eq!(direction.tree.next, 1);
            assert_eq!(direction.tree.inspect(), [(0, 600 * MS)]);
        }
        transform(&rx, &first, &mut [0; 3]);
        let (ticket, _) = begin(s, ROUND);
        assert_eq!(
            finish_one(s, ticket, 3000, &incoming(2, 2, 40, 3)),
            V::Array(vec![3.into(), 3000.into()])
        );
    }
}

#[test]
fn malformed_replies_consume_only_identifiable_tickets() {
    let (s, mut ctx) = setup(7000);
    s.activate(round(B, ROUND, 3), None, 0).unwrap();
    let ms = 1000u64.to_be_bytes();
    let missing = array([V::Null]);
    for reason in [
        "arity", "round", "width", "trust", "rows", "zero", "excess", "refresh",
    ] {
        let (token, _) = begin(&s, ROUND);
        assert_eq!(call(&mut ctx, 65, &[&ROUND, &token[..31]]).0, -1);
        assert!(
            s.book
                .read()
                .unwrap()
                .ticket
                .is_some_and(|(t, _)| t == token)
        );
        let mut args: [&[u8]; 6] = [&ROUND, &token, &ms, &ms, &missing, &missing];
        let over = 3001u64.to_be_bytes();
        let bad_refresh = 999u64.to_be_bytes();
        match reason {
            "arity" => (),
            "round" => args[0] = &[8; 32],
            "width" => args[2] = &ms[..7],
            "trust" => args[5] = &[0xff],
            "rows" => args[4] = &[0x80],
            "zero" => args[2] = &[0; 8],
            "excess" => args[2] = &over,
            "refresh" => args[3] = &bad_refresh,
            _ => unreachable!(),
        }
        let len = if reason == "arity" { 2 } else { 6 };
        assert_eq!(call(&mut ctx, 65, &args[..len]).0, -1, "{reason}");
        assert!(s.book.read().unwrap().ticket.is_none(), "{reason}");
        assert_eq!(
            call(
                &mut ctx,
                65,
                &[&ROUND, &token, &ms, &ms, &missing, &missing]
            )
            .0,
            -1
        );
    }
    let (token, _) = begin(&s, ROUND);
    assert_eq!(call(&mut ctx, 64, &[&[8; 32], &[0]]).0, -1);
    assert!(
        s.book
            .read()
            .unwrap()
            .ticket
            .is_some_and(|(t, _)| t == token)
    );
    assert_eq!(call(&mut ctx, 64, &[&ROUND, &[5]]).0, -1);
    assert!(s.book.read().unwrap().ticket.is_none());
}

#[test]
fn authorization_consumes_anchor_and_cannot_revive() {
    let (s, mut ctx) = setup(7000);
    TIME.set(u64::MAX % MS + 1);
    for ms in [u64::MAX, u64::MAX / MS] {
        assert_eq!(call(&mut ctx, 66, &[]).0, 0);
        assert_eq!(call(&mut ctx, 67, &[&ms.to_be_bytes()]).0, -1);
        assert_eq!(call(&mut ctx, 67, &[&3000u64.to_be_bytes()]).0, -1);
        assert!(!s.closed.load(SeqCst));
        assert_eq!(s.book.read().unwrap().auth, 7 * SECOND);
    }

    for now in [SECOND - 1, SECOND, SECOND + 1] {
        let (s, mut ctx) = setup(1000);
        TIME.set(500 * MS);
        assert_eq!(call(&mut ctx, 66, &[]).0, 0);
        TIME.set(now);
        let code = call(&mut ctx, 67, &[&3000u64.to_be_bytes()]).0;
        assert_eq!(s.closed.load(SeqCst), now >= SECOND);
        let auth = s.book.read().unwrap().auth;
        assert_eq!(
            (code, auth),
            if now < SECOND {
                (0, 3500 * MS)
            } else {
                (-1, 0)
            }
        );
    }

    for ms in [u64::MAX, u64::MAX / MS] {
        let (s, mut ctx) = setup(1000);
        TIME.set(500 * MS);
        assert_eq!(call(&mut ctx, 66, &[]).0, 0);
        TIME.set(SECOND);
        assert_eq!(call(&mut ctx, 67, &[&ms.to_be_bytes()]).0, -1);
        assert!(s.closed.load(SeqCst));
        assert_eq!(s.book.read().unwrap().auth, 0);
    }
}

#[test]
fn failures_close_the_session() {
    let ms = 1000u64.to_be_bytes();
    let missing = array([V::Null]);
    for read in 1..=3 {
        for clock in [MS - 1, u64::MAX, u64::MAX - 121 * SECOND + 1] {
            let (s, mut ctx) = setup(7000);
            s.activate(round(B, ROUND, 3), None, 0).unwrap();
            let rx = s.bind(A, false).unwrap();
            grant(&s, ROUND);
            TIME.set(MS);
            let (token, _) = begin(&s, ROUND);
            ON_READ.set(Some((read, Box::new(move || TIME.set(clock)))));
            assert_eq!(
                call(
                    &mut ctx,
                    65,
                    &[&ROUND, &token, &ms, &ms, &missing, &missing]
                )
                .0,
                -2
            );
            assert!(ON_READ.take().is_none());
            TIME.set(0);
            assert_closed(&rx);
        }
    }
    let (s, mut ctx) = setup(7000);
    s.activate(round(B, ROUND, 3), None, 0).unwrap();
    let rx = s.bind(A, false).unwrap();
    begin(&s, ROUND);
    FAIL_RANDOM.set(true);
    assert_eq!(call(&mut ctx, 64, &[&ROUND, &[0]]).0, -2);
    assert!(!FAIL_RANDOM.get());
    assert_closed(&rx);
}
