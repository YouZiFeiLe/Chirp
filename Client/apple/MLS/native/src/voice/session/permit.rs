//! Permit rules. Session holds the clock or book lock throughout each update.
use super::{INVALID, Id, MS, Result, SECOND, STATE, VOICE_INTERNAL};

pub(super) fn sample(last: &mut u64, reading: Result<u64>) -> Result<u64> {
    match reading {
        Ok(t) if t >= *last && t <= u64::MAX - 121 * SECOND => {
            *last = t;
            Ok(t)
        }
        _ => Err(VOICE_INTERNAL),
    }
}

// Expired authorization closes the session even if the new duration is
// malformed. Overflow alone only rejects the duration.
pub(super) fn authorization(start: u64, ms: u64, now: u64, previous: u64) -> Result<Option<u64>> {
    if previous != 0 && now >= previous {
        return Ok(None);
    }
    let end = start
        .checked_add(ms.checked_mul(MS).ok_or(STATE)?)
        .ok_or(STATE)?;
    Ok((now < end).then_some(end))
}

pub(super) fn cap(grant: Option<u64>, end: u64) -> Option<u64> {
    grant.map(|d| d.min(end))
}

pub(super) fn round_deadline(grant: Option<u64>, hard: u64) -> u64 {
    grant.unwrap_or(hard).min(hard)
}

// Activation has already rechecked the base, host deadline and authorization
// under the book writer. Failure to install a first grant still permits op 64.
pub(super) fn initial_rotation(
    base_eligible: bool,
    now: u64,
    end: u64,
    grant_until: u64,
    proof_until: u64,
) -> (Option<u64>, u64) {
    let grant = grant_until.min(end);
    if !base_eligible || grant.saturating_sub(now) / MS <= 1000 {
        return (None, 0);
    }
    let until = proof_until.min(grant);
    let proof = if until.saturating_sub(now) >= MS {
        until
    } else {
        0
    };
    (Some(grant), proof)
}

// A failed op 65 can reach this independently of claim, even before decoding.
pub(super) fn consume(ticket: &mut Option<(Id, u64)>, token: Id) -> Option<u64> {
    ticket
        .take_if(|(expected, _)| *expected == token)
        .map(|(_, t)| t)
}

pub(super) fn claim(
    ticket: &mut Option<(Id, u64)>,
    token: Id,
    round: Id,
    active: Id,
) -> Result<u64> {
    if round != active {
        return Err(STATE);
    }
    consume(ticket, token).ok_or(STATE)
}

// Only Session::begin creates tickets, using a successful sample as the anchor.
pub(super) fn deadline(start: u64, ttl: u64, refresh: u64, auth: u64, hard: u64) -> Result<u64> {
    if !(1..=3000).contains(&ttl) || refresh != 1000 {
        return Err(INVALID);
    }
    Ok((start + ttl * MS).min(auth).min(hard))
}

pub(super) fn can_commit(now: u64, end: u64, previous: u64) -> bool {
    now < end && now < previous
}
