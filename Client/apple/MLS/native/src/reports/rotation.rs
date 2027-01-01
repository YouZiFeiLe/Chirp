//! Single-use supplement for a same-roster switch. Only the room owns this
//! state. No MLS group, send key or pair copy is needed after freezing.
use super::*;

#[cfg(kani)]
mod proofs;
#[cfg(test)]
mod tests;

pub(crate) const ROTATE_EXPORT: &str = "chirp-voice-tree-v2/rotate";
const MS: u64 = 1_000_000;

pub(crate) struct Rotation {
    pub base: Id,
    export: Option<Box<Key>>,
    challenge: Option<(Id, u64)>,
    frozen: Option<Frozen>,
}

struct Frozen {
    challenges: Vec<u8>,
    wire: Vec<u8>,
    receivers: Vec<Direction>,
    at: u64,
    granted: bool,
}

pub(crate) struct Freeze {
    pub at: u64,
    pub local: Row,
    pub granted: bool,
    pub state: u8,
    pub sequences: Vec<u64>,
}

pub(crate) struct Supplement {
    pub row: Row,
    pub state: u8,
    pub sequence: u64,
}

pub(crate) struct Activation {
    pub base: Id,
    pub host_until: u64,
    pub grant_until: u64,
    pub proof_until: u64,
    pub grace_until: u64,
    pub rows: Vec<Option<Supplement>>,
}

// Absolute native samples, in ns. Host ages are durations at the first
// SWITCH_BEGIN. Never subtract an absolute host time from a native sample.
struct Anchors {
    challenge: u64,
    freeze: u64,
    start: u64,
}

struct Limits {
    host: u64,
    grant: u64,
    proof: u64,
    grace: u64,
}

impl Anchors {
    fn limits(
        &self,
        [qa, aa, sa]: [u64; 3],
        cap: u64,
        grace_ms: u64,
        continuous: u64,
        granted: bool,
        grant: Option<(u64, u64)>,
    ) -> Result<Limits> {
        if self.challenge > self.freeze
            || self.freeze > self.start
            || grace_ms > 1000
            || qa > 120000
            || qa < aa
            || aa < sa
            || !(1..=3000).contains(&cap)
            || continuous > 1
        {
            return Err(INVALID);
        }
        let host_until = self.start + cap * MS;
        let mut grant_until = 0;
        if let Some((ttl, refresh)) = grant {
            if !(1..=3000).contains(&ttl) || refresh != 1000 {
                return Err(INVALID);
            }
            if continuous == 1 && granted {
                grant_until = (self.freeze + ttl * MS)
                    .min(self.start + ttl.saturating_sub(aa) * MS)
                    .min(host_until);
            }
        }
        let switch_end = self.start + 1000u64.saturating_sub(sa) * MS;
        Ok(Limits {
            // A cap below the wire ceiling identifies a real host deadline,
            // even when there is no bundled grant.
            host: if cap < 3000 { host_until } else { u64::MAX },
            grant: grant_until,
            proof: (self.challenge + 5 * SECOND)
                .min(self.start + 5000u64.saturating_sub(qa) * MS)
                .min(switch_end),
            grace: switch_end.min(self.start + grace_ms * MS),
        })
    }
}

struct Direction {
    key: Box<Key>,
    aad: Vec<u8>,
    allowed: u16,
}

impl Direction {
    fn new(x: V, export: &Key, secret: &Key, allowed: u16) -> Self {
        let info = array(["rotate-key".into(), x.clone()]);
        Self {
            key: Box::new(derive(export.as_ref(), secret.as_ref(), &info)),
            aad: array(["rotate-report".into(), x]),
            allowed,
        }
    }

    // Consuming the direction prevents a second use of the zero nonce.
    fn seal(self, row: Row, state: u8, sequence: u64) -> Result<V> {
        row.validate(self.allowed)?;
        let mut plain = Zeroizing::new([0u8; 19]);
        plain[..8].copy_from_slice(&row.rev.to_be_bytes());
        plain[8..10].copy_from_slice(&row.mask.to_be_bytes());
        plain[10] = state;
        plain[11..].copy_from_slice(&sequence.to_be_bytes());
        Ok(V::Bytes(seal(
            self.key.as_slice(),
            [0; 12],
            &self.aad,
            plain.as_ref(),
        )?))
    }

    fn open(&self, packet: &[u8; 35]) -> Result<Supplement> {
        let p = Zeroizing::new(open(self.key.as_slice(), [0; 12], &self.aad, packet)?);
        let row = Row {
            rev: u64::from_be_bytes(fixed(&p[..8])?),
            mask: u16::from_be_bytes(fixed(&p[8..10])?),
        }
        .validate(self.allowed)?;
        if p[10] > 4 {
            return Err(AUTH);
        }
        Ok(Supplement {
            row,
            state: p[10],
            sequence: u64::from_be_bytes(fixed(&p[11..])?),
        })
    }
}

impl Rotation {
    pub fn new(base: Id, export: Key) -> Self {
        Self {
            base,
            export: Some(Box::new(export)),
            challenge: None,
            frozen: None,
        }
    }

    pub fn challenge(&mut self, now: u64) -> Result<Id> {
        if let Some((q, _)) = self.challenge {
            return Ok(q);
        }
        let q = random()?;
        self.challenge = Some((q, now));
        Ok(q)
    }

    pub fn frozen(&self) -> bool {
        self.frozen.is_some()
    }

    pub fn report(
        &mut self,
        context: &Context,
        confirmation: &Hash,
        me: Id,
        peers: &[(Id, &Pair)],
        challenges: &[u8],
        sample: Freeze,
    ) -> Result<Vec<u8>> {
        if let Some(saved) = &self.frozen {
            check(challenges, &saved.challenges)?;
            return Ok(saved.wire.clone());
        }
        let (own, _) = self.challenge.ok_or(STATE)?;
        let scope = context.scope;
        if challenges.len() != 1 + scope.count * 34
            || sample.state > 4
            || peers.len() + 1 != scope.count
            || peers.len() != sample.sequences.len()
        {
            return Err(INVALID);
        }
        let list = decode(challenges)?;
        let qs = list.as_array().ok_or(INVALID)?;
        if qs.len() != scope.count || id(&qs[scope.me])? != own {
            return Err(AUTH);
        }
        for (i, q) in qs.iter().enumerate() {
            id(q)?;
            if qs[..i].contains(q) {
                return Err(AUTH);
            }
        }
        let digest = hash(&[challenges]);
        let x = |from, to, recipient: usize| {
            V::Array(vec![
                context.site.clone(),
                b(context.binding),
                b(confirmation),
                b(self.base),
                b(context.round),
                b(scope.rh),
                b(from),
                b(to),
                b(digest),
                qs[recipient].clone(),
            ])
        };
        // Spend E before touching the first direction. Even on partial failure
        // it is impossible to reseal. The caller discards the whole candidate.
        let export = self.export.take().ok_or(STATE)?;
        let mut packets = Vec::with_capacity(peers.len());
        let mut receivers = Vec::with_capacity(peers.len());
        for ((i, &(peer, pair)), seq) in scope.peers().zip(peers).zip(sample.sequences) {
            let sender =
                Direction::new(x(me, peer, i), &export, &pair.send, scope.allowed(scope.me));
            packets.push(sender.seal(sample.local, sample.state, seq)?);
            receivers.push(Direction::new(
                x(peer, me, scope.me),
                &export,
                &pair.recv,
                scope.allowed(i),
            ));
        }
        let wire = array(packets);
        self.frozen = Some(Frozen {
            challenges: challenges.to_vec(),
            wire: wire.clone(),
            receivers,
            at: sample.at,
            granted: sample.granted,
        });
        Ok(wire)
    }

    // Parse and authenticate outside the media writer. All deadlines here
    // are upper bounds. Only the writer may decide what to install.
    pub fn decide(&self, me: Id, start: u64, grace_ms: u64, wire: &[u8]) -> Result<Activation> {
        let (own, tq) = self.challenge.ok_or(STATE)?;
        let frozen = self.frozen.as_ref().ok_or(STATE)?;
        if wire.len() > 512 {
            return Err(INVALID);
        }
        let init = decode(wire)?;
        let [
            entry,
            q,
            packets,
            grant,
            q_age,
            a_age,
            s_age,
            cap,
            continuous,
        ] = fields(&init)?;
        let boxes = packets.as_array().ok_or(INVALID)?;
        if id(entry)? != me || id(q)? != own || boxes.len() != frozen.receivers.len() {
            return Err(INVALID);
        }
        let grant = if matches!(grant, V::Null) {
            None
        } else {
            let [ttl, refresh] = fields(grant)?;
            Some((num(ttl)?, num(refresh)?))
        };
        let limits = Anchors {
            challenge: tq,
            freeze: frozen.at,
            start,
        }
        .limits(
            [num(q_age)?, num(a_age)?, num(s_age)?],
            num(cap)?,
            grace_ms,
            num(continuous)?,
            frozen.granted,
            grant,
        )?;
        let mut rows = Vec::with_capacity(boxes.len());
        for (direction, packet) in frozen.receivers.iter().zip(boxes) {
            let packet = bytes(packet)?.try_into().map_err(|_| INVALID)?;
            rows.push(direction.open(packet).ok());
        }
        Ok(Activation {
            base: self.base,
            grant_until: limits.grant,
            proof_until: limits.proof,
            host_until: limits.host,
            grace_until: limits.grace,
            rows,
        })
    }
}
