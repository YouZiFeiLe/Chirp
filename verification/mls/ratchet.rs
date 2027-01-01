//! One arbitrary member of the sets in V1. No slots, tree paths or key bytes.
//! A direction is either a sender for its entire lifetime or a receiver.
pub(super) const LIMIT: u32 = 65_536;
const WINDOW: u32 = 32;
const LIFETIME: u64 = 500_000_000;

#[derive(Clone, Copy, Default, Debug, Eq, PartialEq)]
pub(super) struct Point {
    pub next: u32,
    pub late: Option<u64>,
    pub spent: bool,
}

#[derive(Clone, Copy)]
pub(super) enum Action {
    Media(u32),
    Progress(u32),
}

impl Point {
    pub fn live(self, now: u64) -> Self {
        Self {
            late: self.late.filter(|&d| d > now),
            ..self
        }
    }

    pub fn eligible(self, frame: u32, now: u64) -> bool {
        frame < LIMIT && (frame >= self.next || self.live(now).late.is_some())
    }

    pub fn allocate(mut self, frame: u32) -> Self {
        if self.next < LIMIT {
            self.spent |= frame == self.next;
            self.next += 1;
        }
        self
    }

    // 'frame' is a fixed observed number, not necessarily the event's target.
    pub fn step(self, frame: u32, now: u64, action: Action) -> Self {
        let mut p = self.live(now);
        let (edge, consume) = match action {
            Action::Media(i) if i < p.next => {
                if frame == i && p.late.is_some() {
                    p.spent = true;
                    p.late = None;
                }
                return p;
            }
            Action::Media(i) if i < LIMIT => (i, true),
            Action::Progress(f) if p.next < f && f <= LIMIT => (f, false),
            _ => return p,
        };
        if frame < edge.saturating_sub(WINDOW) || frame >= edge {
            p.late = None;
        } else if frame >= p.next {
            p.late = Some(now + LIFETIME);
        }
        p.spent |= consume && frame == edge;
        p.next = edge + u32::from(consume);
        p
    }
}

#[cfg(kani)]
mod proofs {
    use super::*;

    fn frame() -> u32 {
        u32::from(kani::any::<u16>())
    }

    fn tick() -> u64 {
        let now: u64 = kani::any();
        // Session::sample leaves 121 s of headroom (P1). Here 500 ms suffices.
        kani::assume(now <= u64::MAX - LIFETIME);
        now
    }

    fn invariant(p: Point, k: u32) -> bool {
        let upper = k + WINDOW + 1;
        p.next <= LIMIT
            && (!p.spent || (k < p.next && p.late.is_none()))
            && (p.late.is_none() || (k < p.next && p.next <= upper))
    }

    fn prior(next: u32, k: u32) -> Point {
        let p = Point {
            next,
            late: kani::any(),
            spent: kani::any(),
        };
        kani::assume(invariant(p, k));
        p
    }

    fn preserve(before: Point, k: u32, now: u64, action: Action) -> Point {
        let after = before.step(k, now, action);
        assert!(invariant(after, k));
        assert!(after.next >= before.next);
        assert!(!before.spent || after.spent);
        assert!(!before.spent || !after.eligible(k, now));
        if let Some(d) = after.late {
            assert!(d > now);
            if k < before.next {
                assert!(before.late == Some(d));
            } else {
                assert!(u128::from(d) == u128::from(now) + 500_000_000);
            }
        }
        after
    }

    #[kani::proof]
    fn v1_initial_and_allocate() {
        let k = frame();
        let initial = Point::default();
        assert!(
            invariant(initial, k) && !initial.spent && initial.late.is_none() && initial.next == 0
        );
        let next: u32 = kani::any();
        kani::assume(next <= LIMIT);
        let tx = Point {
            next,
            late: None,
            spent: k < next,
        };
        let after = tx.allocate(k);
        assert!(invariant(after, k) && after.late.is_none());
        assert!(after.next == (next + 1).min(LIMIT));
        assert!(after.spent == (k < after.next));
        assert!(after.live(tick()) == after);
        kani::cover!(next == 0 && k == 0 && after.spent, "first send");
        kani::cover!(next == 65535 && k == 65535 && after.spent, "last send");
        kani::cover!(next == LIMIT && tx == after, "exhaustion");
    }

    #[kani::proof]
    fn v1_media() {
        let (k, now, i) = (frame(), tick(), kani::any::<u32>());
        let p = prior(kani::any(), k);
        let q = preserve(p, k, now, Action::Media(i));
        let consumed = k == i && p.eligible(k, now);
        assert!(q.spent == (p.spent || consumed));
        if i >= LIMIT {
            assert!(q == p.live(now));
        } else if i < p.next {
            assert!(q.next == p.next);
            assert!(q.late == if k == i { None } else { p.live(now).late });
        } else {
            assert!(q.next == i + 1);
            assert!(
                q.late.is_some()
                    == (k < i && i <= k + 32 && (p.next <= k || p.live(now).late.is_some()))
            );
        }
        kani::cover!(i == k && i < p.next && !p.spent && q.spent, "late commit");
        kani::cover!(i == k && p.spent && q == p, "duplicate");
        kani::cover!(
            p.next == 0 && i == 65535 && k == 65503 && q.late.is_some(),
            "32nd predecessor"
        );
        kani::cover!(
            k == i && p.late == Some(now) && !q.spent,
            "expired at commit"
        );
        kani::cover!(i == LIMIT && q == p, "out of range");
    }

    #[kani::proof]
    fn v1_progress() {
        let (k, now, f) = (frame(), tick(), kani::any::<u32>());
        let p = prior(kani::any(), k);
        let q = preserve(p, k, now, Action::Progress(f));
        assert!(q.spent == p.spent);
        if p.next < f && f <= LIMIT {
            assert!(q.next == f);
            assert!(
                q.late.is_some()
                    == (k < f && f <= k + 32 && (p.next <= k || p.live(now).late.is_some()))
            );
        } else {
            assert!(q == p.live(now));
        }
        kani::cover!(
            p.next == 0 && f == LIMIT && k == 65535 && q.late.is_some(),
            "terminal gap"
        );
        kani::cover!(
            f > p.next && p.late.is_some() && q.late == p.late && q.next == f,
            "no renewal"
        );
        kani::cover!(f < p.next && q == p, "backward report");
        kani::cover!(f == LIMIT + 1 && q == p, "oversized report");
    }

    #[kani::proof]
    fn v1_expiry_and_cancellation() {
        let (k, now) = (frame(), tick());
        let p = prior(kani::any(), k);
        // A cancelled trial changes only the time at which we normalize.
        let expired = p.live(now);
        let cancelled = expired.live(now);
        assert!(invariant(expired, k) && expired == cancelled);
        assert!(expired.spent == p.spent && expired.next == p.next);
        assert!(expired.late == p.late.filter(|&d| now < d));
        kani::cover!(
            p.late == Some(now + 1) && cancelled == p,
            "live trial cancelled"
        );
        kani::cover!(
            p.late == Some(now) && expired.late.is_none(),
            "deadline equality"
        );
    }

    #[kani::proof]
    fn v1_late_set_fits_ring() {
        // Pairwise separation implies injection into the 32 residues.
        let (i, j, now) = (frame(), frame(), tick());
        let a = prior(kani::any(), i);
        let b = prior(a.next, j);
        kani::assume(i < j);
        kani::assume(a.late.is_none() || b.late.is_none() || j - i < 32);
        let target = kani::any();
        let action = if kani::any() {
            Action::Media(target)
        } else {
            Action::Progress(target)
        };
        let x = a.step(i, now, action);
        let y = b.step(j, now, action);
        assert!(x.next == y.next);
        if x.late.is_some() && y.late.is_some() {
            assert!(j - i < 32 && i % 32 != j % 32);
        }
        kani::cover!(
            j - i == 31 && x.late.is_some() && y.late.is_some(),
            "full span"
        );
        kani::cover!(
            j - i == 32 && a.late.is_some() && x.late.is_none() && y.late.is_some(),
            "slot reused"
        );
    }
}
