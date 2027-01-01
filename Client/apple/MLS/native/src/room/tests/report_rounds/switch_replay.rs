//! A1 and K1. Real control ABI with a scripted native clock. The peer
//! fixtures generate the ordered rows, never an alternative decision.
use super::*;
use crate::tests::{control_call as call, trace_seals};
use serde_json::Value as Json;

const NEXT: Id = [86; 32];
const FOREIGN: Id = [87; 32];
const TRACES: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../../verification/mls/switch-traces.json"
));

fn ok(ctx: &mut ChirpMLSContext, op: u32, args: &[&[u8]]) -> Vec<u8> {
    let (status, out) = call(ctx, op, args);
    assert_eq!(status, 0, "op {op}");
    out
}

struct Group {
    peers: Vec<ChirpMLSContext>,
    me: usize,
    old: Option<Id>,
    rotation: bool,
    roster: Vec<u8>,
    target: Vec<u8>,
    digest: Vec<u8>,
    tags: Vec<Vec<u8>>,
    packets: Vec<Vec<u8>>,
    questions: Vec<V>,
    supplements: Vec<Vec<u8>>,
    q: Option<u64>,
    a: Option<u64>,
    b: Option<u64>,
    ticket: Option<(Id, usize)>,
}

impl Group {
    fn new(kind: &str, n: usize, granted: bool) -> Self {
        NOW.set(0);
        let mut rooms = match kind {
            "first" => Vec::new(),
            "join" | "add" => fixture(n - 1),
            "rotate" | "recover" => fixture(n),
            "shrink" => fixture(n + 1),
            _ => panic!("unknown kind {kind}"),
        };
        if rooms.len() < n {
            let mut newcomer = member(n - 1);
            newcomer.media = Session::new(newcomer.entry, || Ok(NOW.get()));
            rooms.push(newcomer);
        }
        if kind == "shrink" {
            let departed = rooms.pop().unwrap().entry;
            for room in &mut rooms {
                room.remove(departed).unwrap();
            }
        } else if kind == "recover" {
            for room in &mut rooms {
                room.retire();
            }
        }
        // Only establish pairs here. Discard this bootstrap candidate so
        // the first real op 63 below must select and freeze its own target.
        start_all(&mut rooms);
        pair_missing(&mut rooms);
        let me = if kind == "join" { n - 1 } else { 0 };
        let old = rooms[me].active().as_ref().map(|r| r.id);
        let c = rooms[me].candidate.as_ref().unwrap();
        let target = encode(&c.target.value());
        let roster = array(
            c.roster
                .iter()
                .map(|(e, i)| V::Array(vec![b(e), b(i.account), b(i.device), b(i.fingerprint)]))
                .collect::<Vec<_>>(),
        );
        let mut peers = Vec::with_capacity(n);
        for mut room in rooms {
            room.discard();
            if granted && room.active().is_some() {
                permit(&room);
            }
            room.media.intent(true, true).unwrap();
            let mut ctx = crate::ffi::without_expiry_worker(room);
            assert!(ok(&mut ctx, 63, &[&NEXT, &roster, &target]).is_empty());
            peers.push(ctx);
        }
        Self {
            peers,
            me,
            old,
            rotation: kind == "rotate",
            roster,
            target,
            digest: vec![],
            tags: vec![],
            packets: vec![],
            questions: vec![],
            supplements: vec![],
            q: None,
            a: None,
            b: None,
            ticket: None,
        }
    }

    fn local(&mut self) -> &mut ChirpMLSContext {
        &mut self.peers[self.me]
    }

    // Ops 50-52 and 70. All exchanges have zero duration on the replay clock.
    fn build(&mut self) {
        let mut offers = Vec::new();
        let mut packages = Vec::new();
        for (i, ctx) in self.peers.iter_mut().enumerate() {
            let v = decode(&ok(ctx, 50, &[&NEXT, &entry(0)])).unwrap();
            let [offer, package] = fields(&v).unwrap();
            offers.push(offer.clone());
            if i != 0 {
                packages.push(package.clone());
            }
        }
        let offers = array(offers);
        let consent: Vec<_> = self
            .peers
            .iter_mut()
            .map(|ctx| ok(ctx, 51, &[&NEXT, &offers]))
            .collect();
        let mut input = array(packages);
        for (i, ctx) in self.peers.iter_mut().enumerate() {
            let v = decode(&ok(ctx, 52, &[&NEXT, &incoming(&consent, i), &input])).unwrap();
            let [welcome, digest, tags] = fields(&v).unwrap();
            if i == 0 {
                input = bytes(welcome).unwrap().to_vec();
                self.digest = bytes(digest).unwrap().to_vec();
            }
            assert!(bytes(digest).unwrap() == self.digest);
            self.tags.push(bytes(tags).unwrap().to_vec());
            assert_eq!(ok(ctx, 70, &[&NEXT, &[0, 0]]), 1u64.to_be_bytes());
        }
    }

    fn ready(&mut self) {
        self.build();
        let mut rows = Vec::new();
        for ctx in &mut self.peers {
            let wire = ok(ctx, 71, &[&NEXT]);
            assert!(ok(ctx, 71, &[&NEXT]) == wire);
            rows.push(decode(&wire).unwrap());
        }
        self.packets = transpose(&rows);
        for (i, ctx) in self.peers.iter_mut().enumerate() {
            if i != self.me {
                ok(
                    ctx,
                    60,
                    &[
                        &NEXT,
                        &self.digest,
                        &incoming(&self.tags, i),
                        &self.packets[i],
                    ],
                );
                ok(ctx, 72, &[&NEXT]);
            }
        }
    }

    fn challenge(&mut self, now: u64) {
        let qs: Vec<_> = self
            .peers
            .iter_mut()
            .map(|ctx| b(ok(ctx, 74, &[&NEXT])))
            .collect();
        if self.q.is_some() {
            assert!(qs == self.questions);
        } else {
            self.q = Some(now);
            self.questions = qs;
        }
    }

    fn freeze(&mut self, now: u64) {
        let all = array(self.questions.clone());
        let state = if self.a.is_some() { 2 } else { 3 };
        let rows: Vec<_> = self
            .peers
            .iter_mut()
            .map(|ctx| decode(&ok(ctx, 75, &[&NEXT, &all, &[state]])).unwrap())
            .collect();
        let packets = transpose(&rows);
        if self.a.is_some() {
            assert!(packets == self.supplements);
        } else {
            self.supplements = packets;
            self.a = Some(now);
        }
    }

    fn decision(&mut self, action: &str, now: u64, grant: u64, proof: u64) -> i32 {
        let mut id = NEXT;
        if action == "foreign" {
            id = FOREIGN;
        }
        let grace = if self.old.is_some() { 1000u64 } else { 0 };
        let tags = incoming(&self.tags, self.me);
        let digest = if action == "invalid" {
            &[][..]
        } else {
            &self.digest
        };
        let ms = grace.to_be_bytes();
        let ctx = &mut self.peers[self.me];
        let use_rotation = if action == "wrong" {
            !self.rotation
        } else {
            self.rotation
        };
        if !use_rotation {
            let (code, out) = call(ctx, 53, &[&id, digest, &tags, &ms]);
            assert!(code != 0 || out.is_empty());
            return code;
        }
        let init = if let Some(start) = self.b.filter(|_| self.rotation) {
            array([
                b(entry(self.me)),
                self.questions[self.me].clone(),
                decode(&self.supplements[self.me]).unwrap(),
                full_grant(),
                (start - self.q.unwrap()).into(),
                (start - self.a.unwrap()).into(),
                0.into(),
                3000.into(),
                u8::from(action != "veto").into(),
            ])
        } else {
            array([])
        };
        let (code, out) = call(ctx, 76, &[&id, digest, &tags, &ms, &init]);
        if code == 0 {
            let audio = if proof > 0 { 3.into() } else { V::Null };
            assert_eq!(
                out,
                array([
                    grant.saturating_sub(now).into(),
                    proof.saturating_sub(now).into(),
                    V::Array(vec![audio; self.peers.len() - 1])
                ])
            );
        }
        code
    }
}

fn permit_request(ctx: &mut ChirpMLSContext, round: Id) -> Result<(Id, usize)> {
    let (code, bytes) = call(ctx, 64, &[&round, &[3]]);
    if code != 0 {
        assert_eq!(code, -1);
        return Err(STATE);
    }
    let v = decode(&bytes)?;
    let [ticket, audio, reports] = fields(&v)?;
    let n = reports.as_array().unwrap().len();
    assert_eq!(audio.as_array().unwrap().len(), n);
    Ok((id(ticket)?, n))
}

fn permit_reply(ctx: &mut ChirpMLSContext, round: Id, (ticket, peers): (Id, usize)) -> i32 {
    let missing = array(vec![V::Null; peers]);
    call(
        ctx,
        65,
        &[
            &round,
            &ticket,
            &3000u64.to_be_bytes(),
            &1000u64.to_be_bytes(),
            &missing,
            &missing,
        ],
    )
    .0
}

impl Group {
    fn step(&mut self, action: &str, now: u64, grant: u64, proof: u64) -> i32 {
        let old = self.old.unwrap_or(FOREIGN);
        match action {
            "ready" => self.ready(),
            "challenge" => self.challenge(now),
            "freeze" => self.freeze(now),
            "retry" => {
                return call(
                    &mut self.peers[self.me],
                    63,
                    &[&NEXT, &self.roster, &self.target],
                )
                .0;
            }
            "candidatePermit" => return call(self.local(), 64, &[&NEXT, &[3]]).0,
            "discard" => return call(self.local(), 54, &[&NEXT]).0,
            "verify" => {
                return call(
                    &mut self.peers[self.me],
                    60,
                    &[
                        &NEXT,
                        &self.digest,
                        &incoming(&self.tags, self.me),
                        &self.packets[self.me],
                    ],
                )
                .0;
            }
            "check" => return call(self.local(), 72, &[&NEXT]).0,
            "anchor" => {
                let status = call(self.local(), 68, &[&NEXT]).0;
                if status == 0 {
                    self.b.get_or_insert(now);
                }
                return status;
            }
            "activate" | "wrong" | "invalid" | "foreign" | "veto" => {
                return self.decision(action, now, grant, proof);
            }
            "begin" => {
                let Ok(ticket) = permit_request(self.local(), old) else {
                    return -1;
                };
                self.ticket = Some(ticket);
            }
            "reply" => {
                let ticket = self.ticket.unwrap();
                return permit_reply(self.local(), old, ticket);
            }
            "renew" => {
                let id = if call(self.local(), 73, &[&NEXT]).0 == 0 {
                    NEXT
                } else {
                    old
                };
                let Ok(ticket) = permit_request(self.local(), id) else {
                    return -1;
                };
                return permit_reply(self.local(), id, ticket);
            }
            "suspend" | "stop" => {
                return call(self.local(), 69, &[&old, &[u8::from(action == "suspend")]]).0;
            }
            "formal" | "withdraw" => {
                let removed = if action == "withdraw" {
                    self.peers.len() - 1
                } else {
                    1
                };
                return call(self.local(), 44, &[&entry(removed)]).0;
            }
            "self" => {
                let me = entry(self.me);
                return call(self.local(), 44, &[&me]).0;
            }
            "leave" => return call(self.local(), 45, &[]).0,
            "revoke" => {
                let s = self.local().media().unwrap();
                // SAFETY: retain a strong reference throughout revocation.
                unsafe { chirp_voice_revoke(&*s) };
            }
            _ => panic!("unknown switch operation {action}"),
        }
        0
    }
}

#[test]
fn shared_switch_traces() {
    let data: Json = serde_json::from_str(TRACES).unwrap();
    let cases = data["cases"].as_array().unwrap();
    let mut count = 0;
    for case in cases {
        let n = usize::try_from(case["n"].as_u64().unwrap()).unwrap();
        let kind = case["kind"].as_str().unwrap();
        let mut g = Group::new(kind, n, case["grant"].as_bool().unwrap());
        let session = g.local().media().unwrap();
        let own = entry(g.me);
        let mut sender = session.bind(own, true).ok();
        let mut receiver = None;
        let mut closed = false;
        let mut suspended = false;
        for step in case["steps"].as_array().unwrap() {
            let (at, op, code, active, grant, grace, send, proof, pending): (
                u64,
                String,
                i32,
                u8,
                u64,
                u64,
                i32,
                u64,
                i64,
            ) = serde_json::from_value(step.clone()).unwrap();
            let label = format!("{} step {op} at {at}", case["name"]);
            assert!(at * MS >= NOW.get());
            NOW.set(at * MS);
            assert_eq!(g.step(&op, at, grant, proof), code, "{label}");
            closed |= matches!(op.as_str(), "revoke" | "leave" | "self");
            suspended |= code == 0 && matches!(op.as_str(), "suspend" | "stop");
            let expected = match active {
                0 => None,
                1 => Some(g.old.unwrap()),
                2 => Some(NEXT),
                _ => panic!("bad round at {label}"),
            };
            // Both probes use the public ABI. Neither a candidate nor a
            // previous receive-only round may be returned as the active view.
            for id in [g.old, Some(NEXT)].into_iter().flatten() {
                let (status, wire) = call(g.local(), 73, &[&id]);
                let installed = Some(id) == expected;
                assert_eq!(status, if installed { 0 } else { -1 }, "{label}");
                assert_eq!(session.check_chat(id, false).is_ok(), installed, "{label}");
                assert_eq!(
                    session.check_chat(id, true).is_ok(),
                    installed && !(active == 1 && suspended),
                    "{label}"
                );
                if id == NEXT && installed && g.rotation {
                    let v = decode(&wire).unwrap();
                    let [_, _, rows] = fields(&v).unwrap();
                    assert_eq!(rows.as_array().unwrap().len(), n, "{label}");
                    for (i, row) in rows.as_array().unwrap().iter().enumerate() {
                        if i == g.me {
                            continue;
                        }
                        let [_, mask, left, state] = fields(row).unwrap();
                        assert_eq!(num(left).unwrap(), proof.saturating_sub(at), "{label}");
                        assert_eq!(num(mask).ok(), (proof > at).then_some(0), "{label}");
                        assert_eq!(
                            state.as_text().unwrap(),
                            if proof > at { "fresh" } else { "pending" },
                            "{label}"
                        );
                    }
                }
            }
            let ticket = u64::try_from(pending)
                .ok()
                .map(|t| (g.ticket.unwrap().0, t * MS));
            session.check_cutover(expected, grant * MS, grace * MS, ticket);
            if sender.is_none() {
                sender = session.bind(own, true).ok();
                assert_eq!(sender.is_some(), active != 0, "{label}");
            }
            if let Some(tx) = &sender {
                // SAFETY: the original binding stays owned even across leave.
                assert_eq!(unsafe { chirp_voice_permitted(&**tx) }, send, "{label}");
            }
            if receiver.is_none() && active != 0 {
                receiver = session.bind(entry(usize::from(g.me == 0)), false).ok();
                let members = n - usize::from(active == 1 && kind == "add");
                assert_eq!(receiver.is_some(), members > 1, "{label}");
            }
            if let Some(rx) = &receiver {
                // SAFETY: the caller retains its original binding.
                assert_eq!(
                    unsafe { chirp_voice_permitted(&**rx) },
                    i32::from(grant > at || grace > at),
                    "{label}"
                );
            }
            if closed {
                assert!(
                    session.auth_begin().is_err() && session.bind(own, true).is_err(),
                    "{label}"
                );
            }
            count += 1;
        }
    }
    assert_eq!((cases.len(), count), (29, 241));
}

#[test]
fn lost_requests_and_partial_active_reports_spend_only_attempted_directions() {
    let mut g = Group::new("rotate", 3, false);
    let old = g.old.unwrap();
    let ctx = g.local();
    // Lose the first request, then fail once in each direction. Every
    // attempt spends its own number before seal, even the failing attempt.
    for (fail_at, expected) in [
        (None, vec![(18, 1), (18, 1)]),
        (Some(1), vec![(18, 2)]),
        (Some(2), vec![(18, 3), (18, 2)]),
        (None, vec![(18, 4), (18, 3)]),
    ] {
        let ((code, wire), attempts) = trace_seals(fail_at, || call(ctx, 64, &[&old, &[3]]));
        assert_eq!(attempts, expected);
        assert_eq!(code, if fail_at.is_some() { -1 } else { 0 });
        if code == 0 {
            let v = decode(&wire).unwrap();
            let [_, audio, reports] = fields(&v).unwrap();
            assert_eq!(fields::<2>(audio).unwrap(), &[V::Null, V::Null]);
            for (packet, (_, seq)) in fields::<2>(reports).unwrap().iter().zip(expected) {
                assert!(bytes(packet).unwrap().starts_with(&seq.to_be_bytes()));
            }
        } else {
            ctx.media().unwrap().check_cutover(Some(old), 0, 0, None);
        }
    }
}

#[test]
fn candidate_and_supplement_retries_never_reseal_after_partial_failure() {
    for (op, len) in [(71, 10), (75, 19)] {
        for fail_at in [None, Some(2)] {
            let mut g = Group::new("rotate", 3, true);
            let old = g.old.unwrap();
            if op == 71 {
                g.build();
            } else {
                g.ready();
                assert_eq!(g.step("verify", 0, 0, 0), 0);
                assert_eq!(g.step("check", 0, 0, 0), 0);
                g.challenge(0);
            }
            let all = array(g.questions.clone());
            let ctx = g.local();
            let mut attempt = |fail_at, state| {
                trace_seals(fail_at, || {
                    if op == 71 {
                        call(ctx, op, &[&NEXT])
                    } else {
                        call(ctx, op, &[&NEXT, &all, &[state]])
                    }
                })
            };
            let ((code, first), sealed) = attempt(fail_at, 3);
            assert_eq!(sealed, [(len, 0), (len, 0)]);
            NOW.set(100 * MS);
            let ((again, retry), repeated) = attempt(None, 4);
            assert!(repeated.is_empty());
            if fail_at.is_some() {
                assert_eq!((code, again), (-1, -1));
                assert_eq!(call(ctx, 68, &[&NEXT]).0, -1);
                assert_eq!(call(ctx, 70, &[&NEXT, &[0, 2]]).0, -1);
                assert_eq!(call(ctx, 73, &[&old]).0, 0);
                assert!(permit_request(ctx, old).is_ok());
            } else {
                assert_eq!((code, again), (0, 0));
                assert!(first == retry);
                let row = decode(&first).unwrap();
                assert!(
                    fields::<2>(&row)
                        .unwrap()
                        .iter()
                        .all(|p| bytes(p).unwrap().len() == len + 16)
                );
            }
        }
    }
}
