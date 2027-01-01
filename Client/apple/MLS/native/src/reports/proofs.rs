//! K1 and R1 contracts for one roster. See verification/mls/README.md.
use super::*;

#[kani::proof]
fn k1_nonce_encoding_and_injectivity() {
    let seq: u64 = kani::any();
    let other: u64 = kani::any();
    let nonce: [u8; 12] = Direction::nonce(seq);

    assert!(nonce[..4] == [0; 4]);
    assert!(u64::from_be_bytes(nonce[4..].try_into().unwrap()) == seq);
    assert!((nonce == Direction::nonce(other)) == (seq == other));

    kani::cover!(seq == 0 && other == 1, "zero and first active nonce");
    kani::cover!(seq == 1 && other == u64::MAX, "first and last active nonce");
    kani::cover!(seq == u64::MAX && other == seq, "last nonce round trip");
}

// The roster parser and Context::new establish these bounds. Keep the
// protocol limit explicit so changing the implementation prompts a review.
const _: () = assert!(room::MAX_ROOM_MEMBERS == 10);

pub(super) fn any_scope() -> Scope {
    let count: usize = kani::any();
    let me: usize = kani::any();
    kani::assume(1 <= count && count <= 10);
    kani::assume(me < count);
    Scope {
        revision: kani::any(),
        rh: kani::any(),
        me,
        count,
    }
}

// Read the set of member indices from least to most significant bit.
// This specification never constructs or uses the implementation's mask.
fn legal_mask(mut mask: u16, count: usize, sender: usize) -> bool {
    for member in 0..16 {
        if mask % 2 == 1 && (member >= count || member == sender) {
            return false;
        }
        mask /= 2;
    }
    true
}

fn any_row() -> Row {
    Row {
        rev: kani::any(),
        mask: kani::any(),
    }
}

pub(super) fn legal_row(count: usize, sender: usize) -> Row {
    let row = any_row();
    kani::assume(row.rev > 0 && legal_mask(row.mask, count, sender));
    row
}

#[kani::proof]
#[kani::unwind(11)]
fn r1_peers_in_roster_order() {
    let scope = any_scope();
    let mut peers = scope.peers();
    for member in 0..scope.count {
        if member != scope.me {
            assert!(peers.next() == Some(member));
        }
    }
    assert!(peers.next().is_none());
    kani::cover!(scope.count == 1, "solo roster");
    kani::cover!(
        scope.count == 10 && scope.me == 9,
        "last member of full roster"
    );
}

#[kani::proof]
fn r1_allowed_and_validate() {
    let scope = any_scope();
    let sender: usize = kani::any();
    kani::assume(sender < scope.count);
    let allowed = scope.allowed(sender);
    for member in 0..16 {
        let present = (allowed >> member) % 2 == 1;
        assert!(present == (member < scope.count && member != sender));
    }

    let row = any_row();
    let result = row.validate(allowed);
    if row.rev > 0 && legal_mask(row.mask, scope.count, sender) {
        assert!(result == Ok(row));
    } else {
        assert!(result == Err(AUTH));
    }
    kani::cover!(
        row.rev == 0 && row.mask == 0 && result.is_err(),
        "uninitialized row"
    );
    kani::cover!(
        scope.count == 1 && row.mask == 0 && result.is_ok(),
        "valid empty mask"
    );
    kani::cover!(
        scope.count == 10 && sender != scope.me && row.mask == 1 << 9 && result.is_ok(),
        "tenth peer"
    );
    kani::cover!(
        row.rev > 0 && row.mask == 1 << sender && result.is_err(),
        "sender bit"
    );
    kani::cover!(
        row.rev > 0 && row.mask == 0x8000 && result.is_err(),
        "out of roster"
    );
}

#[kani::proof]
fn r1_set_local_revision() {
    let scope = any_scope();
    let initial = Row::default();
    assert!(initial.rev == 0 && initial.mask == 0);
    let before = if kani::any() {
        initial
    } else {
        legal_row(scope.count, scope.me)
    };
    let mask: u16 = kani::any();
    let result = before.set(mask, scope.allowed(scope.me));

    let changed = before.rev == 0 || before.mask != mask;
    let revision = u128::from(before.rev) + u128::from(changed);
    let legal = legal_mask(mask, scope.count, scope.me);
    assert!(result.is_ok() == (legal && revision <= u128::from(u64::MAX)));
    if let Ok(after) = result {
        assert!(after.mask == mask && u128::from(after.rev) == revision);
    }
    kani::cover!(
        before.rev == 0 && mask == 0 && result.is_ok(),
        "first empty write"
    );
    kani::cover!(
        before.rev == 0 && mask != 0 && result.is_ok(),
        "first nonempty write"
    );
    kani::cover!(before.rev == 1 && changed && result.is_ok(), "changed mask");
    kani::cover!(
        before.rev == u64::MAX - 1 && changed && result.is_ok(),
        "last revision"
    );
    kani::cover!(
        before.rev == u64::MAX && !changed && result.is_ok(),
        "idempotent at maximum"
    );
    kani::cover!(!legal && before.rev == 1 && result.is_err(), "illegal mask");
    kani::cover!(
        legal && before.rev == u64::MAX && changed && result.is_err(),
        "revision exhausted"
    );
}
