//! V1 implementation checks. Opaque labels carry the direction and full heap path.
use super::*;
use crate::voice::ratchet::{Action, LIMIT, Point};

const _: () = assert!(LIMIT == END && MS == 1_000_000);
const C: Hash = [1; 48];
const S: Id = [2; 32];

fn label(path: u32) -> [u8; 32] {
    let mut bytes = [0; 32];
    bytes[..4].copy_from_slice(&path.to_be_bytes());
    bytes[4] = C[0];
    bytes[5] = S[0];
    bytes
}

fn node(base: u32, h: usize) -> [u8; 32] {
    label((LIMIT + base) >> h)
}

fn path(k: &[u8]) -> u32 {
    assert!(k.len() == 32 && k[4] == C[0] && k[5] == S[0]);
    u32::from_be_bytes([k[0], k[1], k[2], k[3]])
}

fn check_node(k: &[u8], base: u32, h: usize) {
    assert!(path(k) == (LIMIT + base) >> h);
}

// Only the value in a live slot is observable. v1_slot_clear checks the
// real write and zeroize separately, including the bytes of a vacant slot.
#[allow(dead_code)]
fn discard(_: &mut Secret) {}

#[allow(dead_code)] // Referenced via #[kani::stub].
fn derive_root(key: &mut Secret, salt: &[u8], export: &[u8], info: &[&[u8]]) {
    assert!(salt == C && export == [3; 32]);
    assert!(info.len() == 2 && info[0] == b"chirp-voice-init-v1" && info[1] == S);
    key.write(&label(1));
}

#[allow(dead_code)] // Referenced via #[kani::stub].
fn derive_children(
    c: &Hash,
    s: &Id,
    key: &[u8],
    h: usize,
    base: u32,
    out: &mut Zeroizing<[u8; 64]>,
) {
    assert!(c[0] == C[0] && s[0] == S[0]);
    assert!((1..=16).contains(&h) && base < LIMIT && (base >> h) << h == base);
    check_node(key, base, h);
    let path = path(key);
    out[..32].copy_from_slice(&label(2 * path));
    out[32..].copy_from_slice(&label(2 * path + 1));
}

// The binary digits of the suffix length select its ascending dyadic blocks.
fn block(next: u32, h: usize) -> Option<u32> {
    let left = LIMIT - next;
    let size = 1u32 << h;
    (left & size != 0).then_some(LIMIT - ((left >> h) << h))
}

fn frontier(tree: &Tree) {
    check_suffix(&tree.future, tree.next)
}

fn check_suffix(future: &[Slot; 17], next: u32) {
    let mut cursor = next;
    for (h, slot) in future.iter().enumerate() {
        assert!(slot.base == block(next, h));
        assert!(slot.until == 0);
        if let Some(b) = slot.base {
            assert!(b == cursor && (b >> h) << h == b);
            check_node(slot.key.bytes(), b, h);
            cursor += 1 << h;
        }
    }
    assert!(cursor == LIMIT);
}

fn no_trial(tree: &Tree) {
    assert!(tree.height == 0 && tree.leaf.base.is_none());
    for slot in &tree.siblings {
        assert!(slot.base.is_none());
    }
}

#[kani::proof]
#[kani::unwind(49)]
#[kani::stub(Secret::derive, derive_root)]
fn v1_tree_origin() {
    let tree = std::mem::ManuallyDrop::new(Tree::new(C, S, &[3; 32]));
    assert!(tree.next == 0 && tree.c == C && tree.s == S);
    frontier(&tree);
    no_trial(&tree);
    for slot in &tree.late {
        assert!(slot.base.is_none());
    }
    kani::cover!(tree.future[16].base == Some(0), "one full root");
}

fn empty(next: u32) -> Tree {
    Tree {
        c: C,
        s: S,
        next,
        future: Default::default(),
        late: Default::default(),
        siblings: Default::default(),
        leaf: Slot::default(),
        height: 0,
    }
}

fn tree_at(next: u32) -> Tree {
    let mut tree = empty(next);
    for (h, slot) in tree.future.iter_mut().enumerate() {
        if let Some(b) = block(next, h) {
            slot.put(b, &node(b, h), 0);
        }
    }
    tree
}

#[kani::proof]
fn v1_future_partition() {
    let next: u32 = kani::any();
    kani::assume(next <= LIMIT);
    let i = u32::from(kani::any::<u16>());
    let mut hits = 0;
    let mut cursor = next;
    for h in 0..17 {
        if let Some(b) = block(next, h) {
            assert!(b == cursor && (b >> h) << h == b);
            if b == (i >> h) << h {
                hits += 1;
            }
            cursor += 1 << h;
        }
    }
    assert!(cursor == LIMIT && hits == i32::from(i >= next));
    kani::cover!(next == 1 && hits == 1, "all lower blocks");
    kani::cover!(next == LIMIT && hits == 0, "empty suffix");
}

fn containing() -> (u32, u32, usize) {
    let next = u32::from(kani::any::<u16>());
    let i = u32::from(kani::any::<u16>());
    let height: usize = kani::any();
    // v1_future_partition proves existence and uniqueness of this height.
    kani::assume(next <= i && height <= 16);
    kani::assume(block(next, height) == Some((i >> height) << height));
    (next, i, height)
}

// Independent membership test: an earlier block of the old suffix, or a
// path diverging to the left at bit h inside the covering block.
fn skipped(next: u32, i: u32, height: usize, h: usize, k: u32) -> bool {
    h < height && (block(next, h) == Some((k >> h) << h) || (k < i && ((k ^ i) >> h) == 1))
}

#[kani::proof]
fn v1_skipped_partition() {
    let (next, i, height) = containing();
    let k = u32::from(kani::any::<u16>());
    let mut hits = 0;
    for h in 0..17 {
        hits += u32::from(skipped(next, i, height, h, k));
    }
    assert!(hits == u32::from(next <= k && k < i));
    kani::cover!(next == i && hits == 0, "no gap");
    kani::cover!(next == 0 && i == 65535 && hits == 1, "largest gap");
    kani::cover!(
        next == 1 && i == 65535 && k == 1 && hits == 1,
        "old singleton"
    );
}

#[kani::proof]
fn v1_advance_level() {
    let (next, i, height) = containing();
    let k = u32::from(kani::any::<u16>());
    let h: usize = kani::any();
    kani::assume(h <= 16);
    let mut old = Slot::default();
    let mut sibling = Slot::default();
    if let Some(b) = block(next, h) {
        old.put(b, &node(b, h), 0);
    }
    if h < height {
        let b = ((i >> h) ^ 1) << h;
        sibling.put(b, &node(b, h), 0);
    }
    let mut hits = 0;
    let mut calls = 0;
    if h <= height {
        old.advance(i, (h < height).then_some(&sibling), |b, key| {
            let end = b + (1 << h);
            assert!(b >= next && (b >> h) << h == b && end <= i);
            assert!(end <= i.saturating_sub(32) + 32);
            check_node(key, b, h);
            hits += u32::from(b <= k && k < end);
            calls += 1;
        });
    }
    assert!(hits == u32::from(skipped(next, i, height, h, k)));
    assert!(old.base == block(i + 1, h) && old.until == 0);
    if let Some(b) = old.base {
        check_node(old.key.bytes(), b, h);
    }
    kani::cover!(h == height && old.base.is_none(), "consumed block");
    kani::cover!(h < height && old.base.is_some(), "right sibling retained");
    kani::cover!(h > height && old.base.is_some(), "upper block unchanged");
    kani::cover!(calls == 2 && hits == 1, "old and left both skipped");
}

#[kani::proof]
#[kani::unwind(65)]
#[kani::stub(split, derive_children)]
fn v1_descend_level() {
    let i = u32::from(kani::any::<u16>());
    let d: usize = kani::any();
    kani::assume((1..=16).contains(&d));
    let b = (i >> d) << d;
    let mut leaf = Slot::default();
    let mut sibling = Slot::default();
    leaf.put(b, &node(b, d), 0);
    let chosen = leaf.descend(&C, &S, i, d, b, &mut sibling);
    let h = d - 1;
    assert!(chosen == (i >> h) << h && leaf.base == Some(chosen) && leaf.until == 0);
    check_node(leaf.key.bytes(), chosen, h);
    let other = ((i >> h) ^ 1) << h;
    assert!(sibling.base == Some(other) && sibling.until == 0);
    check_node(sibling.key.bytes(), other, h);
    kani::cover!(d == 16 && other > i, "root left");
    kani::cover!(d == 1 && chosen == 65535, "last right");
}

#[allow(dead_code)] // Contract checked by v1_descend_level.
fn one_level(
    leaf: &mut Slot,
    c: &Hash,
    s: &Id,
    i: u32,
    d: usize,
    b: u32,
    sibling: &mut Slot,
) -> u32 {
    assert!(c[0] == C[0] && s[0] == S[0] && (1..=16).contains(&d));
    assert!((i >> d) << d == b && leaf.base == Some(b) && sibling.base.is_none());
    check_node(leaf.key.bytes(), b, d);
    let h = d - 1;
    let chosen = (i >> h) << h;
    let other = ((i >> h) ^ 1) << h;
    leaf.put(chosen, &node(chosen, h), 0);
    sibling.put(other, &node(other, h), 0);
    chosen
}

type LateSlots = [Option<(u32, u64)>; 32];

// Both speculative descent and cancellation must leave the entire ring
// untouched, including entries that will be pruned only on a later sweep.
fn populate_late(tree: &mut Tree) -> LateSlots {
    let entries: LateSlots = kani::any();
    for (pos, slot) in tree.late.iter_mut().enumerate() {
        if let Some((n, deadline)) = entries[pos] {
            kani::assume(n < tree.next && tree.next <= n + 33 && n % 32 == pos as u32);
            slot.put(n, &node(n, 0), deadline);
        }
    }
    entries
}

fn check_late(tree: &Tree, entries: &LateSlots) {
    for (pos, slot) in tree.late.iter().enumerate() {
        check_slot(slot, entries[pos]);
    }
}

#[kani::proof]
#[kani::stub(Slot::descend, one_level)]
fn v1_forward_trial() {
    let i = u32::from(kani::any::<u16>());
    let next: u32 = kani::any();
    kani::assume(next <= i);
    let mut tree = std::mem::ManuallyDrop::new(tree_at(next));
    let old = populate_late(&mut tree);
    let key = tree.trial_future(i).unwrap();
    check_node(key.bytes(), i, 0);
    assert!(tree.next == next && tree.leaf.base == Some(i));
    frontier(&tree);
    check_late(&tree, &old);
    let height = tree.height;
    assert!(height <= 16 && tree.future[height].base == Some((i >> height) << height));
    for (h, slot) in tree.siblings.iter().enumerate() {
        if h < height {
            let b = ((i >> h) ^ 1) << h;
            assert!(slot.base == Some(b));
            check_node(slot.key.bytes(), b, h);
        } else {
            assert!(slot.base.is_none());
        }
    }
    kani::cover!(
        height == 0 && next == 1 && old[0].is_some(),
        "single-leaf block with a retained gap"
    );
    kani::cover!(height == 16 && i == 65535, "deepest right path");
    kani::cover!(height == 16 && i == 0, "deepest left path");
}

#[kani::proof]
#[kani::stub(<Secret as Zeroize>::zeroize, discard)]
fn v1_cancel() {
    let (next, height): (u32, usize) = kani::any();
    kani::assume(next <= LIMIT && height <= 16);
    let mut tree = std::mem::ManuallyDrop::new(tree_at(next));
    tree.height = height;
    let i = u32::from(kani::any::<u16>());
    tree.leaf.put(i, &node(i, 0), 0);
    for (h, slot) in tree.siblings.iter_mut().enumerate() {
        if h < height {
            let b = ((i >> h) ^ 1) << h;
            slot.put(b, &node(b, h), 0);
        }
    }
    let old = populate_late(&mut tree);
    tree.cancel();
    no_trial(&tree);
    assert!(tree.next == next);
    frontier(&tree);
    check_late(&tree, &old);
    kani::cover!(height == 0 && next == LIMIT, "no siblings");
    kani::cover!(height == 16 && next == 0, "whole trial discarded");
    kani::cover!(
        height == 15 && next == 32 && old[0].is_some(),
        "retained live slot"
    );
}

fn check_slot(slot: &Slot, expected: Option<(u32, u64)>) {
    assert!(slot.base == expected.map(|(n, _)| n));
    if let Some((n, until)) = expected {
        assert!(slot.until == until);
        check_node(slot.key.bytes(), n, 0);
    } else {
        assert!(slot.until == 0);
    }
}

fn residue() -> u32 {
    u32::from(kani::any::<u8>()) % 32
}

// The only number with residue j in [floor, floor + 32).
fn candidate(floor: u32, j: u32) -> u32 {
    floor + ((j + 32 - floor % 32) % 32)
}

// Pointwise contract for a whole subtree. No reads of old slots, no effect
// on this slot if the subtree and the retained window do not meet here.
fn cache_at(w: &Cache<'_>, b: u32, h: usize, key: &[u8], j: u32) -> Option<(u32, u64)> {
    assert!(h <= 16 && b < LIMIT && (b >> h) << h == b);
    let end = b + (1 << h);
    assert!(w.floor <= LIMIT && end <= LIMIT && end <= w.floor + 32);
    assert!(w.c[0] == C[0] && w.s[0] == S[0]);
    check_node(key, b, h);
    let k = candidate(w.floor, j);
    (b <= k && k < end).then_some((k, w.until))
}

#[kani::proof]
#[kani::unwind(65)]
#[kani::stub(split, derive_children)]
fn v1_cache_induction() {
    let (b, h, floor, until): (u32, usize, u32, u64) = kani::any();
    kani::assume(h <= 16 && b < LIMIT && (b >> h) << h == b && floor <= LIMIT);
    let end = b + (1 << h);
    kani::assume(end <= LIMIT && end <= floor + 32);
    let j = residue();
    let mut late = std::mem::ManuallyDrop::new(<[Slot; 32]>::default());
    // An unrelated slot must survive pruning and a write to another
    // residue. An old entry in the selected slot can also be overwritten.
    let old: Option<(u16, u64)> = kani::any();
    let old = old.map(|(n, d)| (u32::from(n), d));
    if let Some((n, d)) = old {
        kani::assume(n % 32 == j);
        for (pos, slot) in late.iter_mut().enumerate() {
            if pos == j as usize {
                slot.put(n, &node(n, 0), d);
            }
        }
    }
    let mut w = Cache {
        c: &C,
        s: &S,
        late: &mut late,
        floor,
        until,
    };
    let mut children = 0;
    let mut effect = None;
    w.visit(b, h, &node(b, h), |window, base, depth, key| {
        assert!(depth < h && depth + 1 == h);
        assert!(base == b + (children << depth) && window.floor == floor && window.until == until);
        children += 1;
        if let Some(write) = cache_at(window, base, depth, key, j) {
            assert!(effect.is_none());
            effect = Some(write);
        }
    });
    assert!(children == if h > 0 && end > floor { 2 } else { 0 });
    // Work backwards from the exclusive end, independently of candidate().
    let last = end - 1;
    let distance = (last + 32 - j) % 32;
    let write = b.max(floor) + distance <= last;
    let expected = if write {
        let k = last - distance;
        assert!(k % 32 == j && k >= b && k >= floor && k < end);
        Some((k, until))
    } else {
        None
    };
    if h != 0 {
        assert!(effect == expected);
    }
    // Keep readback independent of the production subscript. Check the
    // entire copied label, including bytes outside the path and tags.
    let retained = if h == 0 { expected.or(old) } else { old };
    let mut observed = false;
    for (pos, slot) in late.iter().enumerate() {
        if pos == j as usize {
            observed = true;
            check_slot(slot, retained);
            if let Some((n, _)) = retained {
                assert!(slot.key.bytes() == node(n, 0));
            }
        }
    }
    assert!(observed);
    kani::cover!(
        h == 0 && write && old.is_some_and(|(n, _)| n != b),
        "leaf overwrite"
    );
    kani::cover!(h > 0 && end == floor && old.is_some(), "pruned subtree");
    kani::cover!(h == 16 && j == 31 && write, "last leaf of full tree");
    kani::cover!(h == 5 && write && j == 0, "full window");
    kani::cover!(
        h == 0 && b == 43016 && floor == 43008 && j == 8 && until == 2_203_463_450_880 && write,
        "symbolic index regression"
    );
}

#[kani::proof]
fn v1_slot_clear() {
    let mut slot = Slot::default();
    let (b, until, key): (u32, u64, [u8; 32]) = kani::any();
    slot.put(b, &key, until);
    assert!(slot.base == Some(b) && slot.until == until && slot.key.bytes() == key);
    let (new, deadline, replacement): (u32, u64, [u8; 32]) = kani::any();
    slot.put(new, &replacement, deadline);
    assert!(slot.base == Some(new) && slot.until == deadline && slot.key.bytes() == replacement);
    slot.clear();
    assert!(slot.base.is_none() && slot.until == 0 && slot.key.bytes() == [0; 32]);
    slot.clear();
    assert!(slot.base.is_none() && slot.until == 0 && slot.key.bytes() == [0; 32]);
    kani::cover!(
        key[0] != 0 && b != new && until != deadline && replacement[0] != 0,
        "overwrite and clear"
    );
}

// Project each cache effect onto one arbitrary residue. Cache does not
// inspect prior slots. Its caller only issues writes here. Slot 0 stores
// the projection, c[47] selects it independently of the context tag c[0].
impl Cache<'_> {
    #[allow(dead_code)]
    fn observe_cache(&mut self, b: u32, h: usize, key: &[u8]) {
        let j = u32::from(self.c[47]);
        assert!(j < 32);
        if let Some((k, d)) = cache_at(self, b, h, key, j) {
            assert!(self.late[0].base.is_none());
            self.late[0].put(k, &node(k, 0), d);
        }
    }
}

#[kani::proof]
#[kani::unwind(18)]
#[kani::stub(Cache::cache, Cache::observe_cache)]
#[kani::stub(<Secret as Zeroize>::zeroize, discard)]
fn v1_advance_future() {
    let (next, i, height) = containing();
    let (receive, include, until): (bool, bool, u64) = kani::any();
    kani::assume(receive || (!include && next == i));
    let floor = (i + u32::from(include)).saturating_sub(32);
    let j = residue();
    let mut tree = std::mem::ManuallyDrop::new(tree_at(next));
    tree.c[47] = j as u8;
    tree.height = height;
    tree.leaf.put(i, &node(i, 0), 0);
    // A prior gap surviving commit's trim lies in [floor, next). It
    // cannot collide with any of the newly skipped blocks.
    let n = candidate(floor, j);
    let old = if receive && n < next && kani::any() {
        let deadline = kani::any();
        tree.late[0].put(n, &node(n, 0), deadline);
        Some((n, deadline))
    } else {
        None
    };
    for (h, slot) in tree.siblings.iter_mut().enumerate() {
        if h < height {
            let b = ((i >> h) ^ 1) << h;
            slot.put(b, &node(b, h), 0);
        }
    }
    tree.advance_future(i, receive, floor, until);
    assert!(tree.next == next && tree.height == height);
    // The progress caller still needs this exact label after advancing.
    check_slot(&tree.leaf, Some((i, 0)));
    check_suffix(&tree.future, i + 1);
    let retained = receive && next <= n && n < i;
    check_slot(&tree.late[0], retained.then_some((n, until)).or(old));
    kani::cover!(old.is_some() && next < i, "old gap survives a jump");
    kani::cover!(
        height == 16 && i == 65535 && retained,
        "whole tree exhausted"
    );
    kani::cover!(
        include && i == 32 && n == 32 && !retained,
        "target handled separately"
    );
    kani::cover!(!receive && i == next && !retained, "sender");
}

#[kani::proof]
fn v1_expire_slot() {
    let (now, best, limit): (u64, u64, u64) = kani::any();
    let old: Option<(u16, u64)> = kani::any();
    let old = old.map(|(n, d)| (u32::from(n), d));
    let mut slot = Slot::default();
    if let Some((n, d)) = old {
        slot.put(n, &node(n, 0), d);
    }
    let new = slot.expire(now, best);
    let live = old.filter(|&(_, d)| d > now);
    check_slot(&slot, live);
    // For every threshold, merging a slot into the minimum corresponds
    // to a Boolean OR. This also covers the empty prefix (best = MAX).
    assert!((new < limit) == (best < limit || live.is_some_and(|(_, d)| d < limit)));
    assert!(new == live.map_or(best, |(_, d)| if d < best { d } else { best }));
    kani::cover!(
        old == Some((65535, now)) && live.is_none(),
        "deadline equality"
    );
    kani::cover!(new < best && best == u64::MAX, "first live slot");
    kani::cover!(old.is_none() && new == best, "vacancy");
}

#[kani::proof]
#[kani::stub(<Secret as Zeroize>::zeroize, discard)]
fn v1_expire() {
    // Rank the deadlines against now and an arbitrary cut. Each of the 32
    // slots is independently absent, expired, live below or live at the cut.
    let now = 1;
    let limit = 3;
    let prior = kani::any::<[u8; 32]>().map(|v| {
        let rank = u64::from(v & 3);
        (rank != 0).then_some(rank)
    });
    let mut tree = std::mem::ManuallyDrop::new(empty(32));
    for (pos, slot) in tree.late.iter_mut().enumerate() {
        if let Some(until) = prior[pos] {
            slot.base = Some(pos as u32);
            slot.until = until;
        }
    }
    let earliest = tree.expire(now);
    // The minimum is characterized by its comparison with every threshold.
    let mut due = false;
    let mut count = 0;
    for (pos, slot) in tree.late.iter().enumerate() {
        let live = prior[pos].filter(|&d| now < d);
        assert!(slot.base == live.map(|_| pos as u32) && slot.until == live.unwrap_or(0));
        if let Some(d) = live {
            due |= d < limit;
            count += 1;
        }
    }
    assert!(tree.next == 32 && (earliest < limit) == due);
    assert!(
        earliest
            == if due {
                2
            } else if count > 0 {
                3
            } else {
                u64::MAX
            }
    );
    kani::cover!(count == 0 && prior[0] == Some(now), "exact expiry");
    kani::cover!(count == 32 && earliest == now + 1, "all live");
    kani::cover!(
        count == 2 && prior[31] == Some(2) && prior[0] == Some(3),
        "last minimum"
    );
}

// The following harnesses observe next, the late window and the returned
// label. Frontier and temporary sibling effects are checked separately.
#[allow(dead_code)]
fn stage_leaf(t: &mut Tree, i: u32) -> Option<&Secret> {
    assert!(i >= t.next && i < LIMIT && t.height == 0 && t.leaf.base.is_none());
    t.leaf.put(i, &node(i, 0), 0);
    Some(&t.leaf.key)
}

// Compose the disjoint skipped blocks with the recursive cache contract.
// No target is written here. Progress must add it in the real commit.
#[allow(dead_code)]
fn stage_gaps(t: &mut Tree, i: u32, receive: bool, floor: u32, until: u64) {
    assert!(t.next <= i && i < LIMIT && t.leaf.base == Some(i));
    // Exactly the two floors checked by v1_advance_future. Only a receive
    // progress report may include the target in the window.
    assert!(floor == i.saturating_sub(32) || (receive && floor == (i + 1).saturating_sub(32)));
    if receive {
        for (pos, slot) in t.late.iter_mut().enumerate() {
            let n = candidate(floor, pos as u32);
            if t.next <= n && n < i {
                slot.put(n, &node(n, 0), until);
            }
        }
    } else {
        assert!(i == t.next);
    }
}

fn tick() -> u64 {
    let now: u64 = kani::any();
    kani::assume(now <= u64::MAX - 500_000_000);
    now
}

// The observation and the media target may be two different live slots.
// When they alias, a single frame and deadline must describe both.
fn prior_slots(tree: &mut Tree, k: u32, i: u32) -> (Point, Point) {
    let next = tree.next;
    let pick = |frame: u32| {
        let entry: Option<(u16, u64)> = kani::any();
        entry.map(|(n, d)| {
            let n = u32::from(n);
            kani::assume(n < next && next <= n + 33 && n % 32 == frame % 32);
            (n, d)
        })
    };
    let a = pick(k);
    let b = if i % 32 == k % 32 { a } else { pick(i) };
    for (pos, slot) in tree.late.iter_mut().enumerate() {
        let prior = if pos as u32 == k % 32 { a } else { b };
        if let Some((n, d)) = prior
            && pos as u32 == n % 32
        {
            slot.put(n, &node(n, 0), d);
        }
    }
    let point = |frame, entry: Option<(u32, u64)>| Point {
        next,
        late: entry.filter(|&(n, _)| n == frame).map(|(_, d)| d),
        spent: false,
    };
    (point(k, a), point(i, b))
}

fn check_point(t: &Tree, k: u32, now: u64, p: Point) {
    assert!(t.next == p.next);
    assert!(t.admissible(k, now) == p.eligible(k, now));
    no_trial(t);
    for (pos, slot) in t.late.iter().enumerate() {
        if pos as u32 == k % 32 {
            if let Some(n) = slot.base {
                assert!(n < t.next && n % 32 == k % 32);
                check_node(slot.key.bytes(), n, 0);
            }
            let live = (slot.base == Some(k) && slot.until > now).then_some(slot.until);
            assert!(live == p.late);
        }
    }
}

// Keep the three callers together. All admissibility, late, skip and
// include-target branches of the shared trial and commit must be reachable.
#[kani::proof]
#[kani::stub(Tree::trial_future, stage_leaf)]
#[kani::stub(Tree::advance_future, stage_gaps)]
#[kani::stub(<Secret as Zeroize>::zeroize, discard)]
fn v1_tree_operations() {
    let next: u32 = kani::any();
    kani::assume(next <= LIMIT);
    let mut tree = std::mem::ManuallyDrop::new(empty(next));
    if kani::any() {
        let mut key = Secret::default();
        let n = tree.allocate(&mut key);
        assert!(n == (next < LIMIT).then_some(next));
        if let Some(i) = n {
            check_node(key.bytes(), i, 0);
        }
        assert!(tree.next == (next + 1).min(LIMIT));
        no_trial(&tree);
        for slot in &tree.late {
            assert!(slot.base.is_none());
        }
        kani::cover!(n == Some(0), "first leaf");
        kani::cover!(n == Some(65535) && tree.next == LIMIT, "last leaf");
        kani::cover!(n.is_none() && tree.next == LIMIT, "exhausted");
        return;
    }

    let now = tick();
    let k = u32::from(kani::any::<u16>());
    if kani::any() {
        let f: u32 = kani::any();
        let (before, _) = prior_slots(&mut tree, k, k);
        let moved = tree.progress(f, now);
        assert!(moved == (next < f && f <= LIMIT));
        let p = before.step(k, now, Action::Progress(f));
        check_point(&tree, k, now, p);
        kani::cover!(
            moved && f == LIMIT && k == 65535 && p.late.is_some(),
            "target retained"
        );
        kani::cover!(moved && k + 32 == f && p.late.is_some(), "left boundary");
        kani::cover!(
            moved && before.late.is_some() && p.late == before.late,
            "original deadline"
        );
        kani::cover!(!moved && f > LIMIT, "invalid progress");
        return;
    }

    let (i, accept): (u32, bool) = kani::any();
    let (before, target) = prior_slots(&mut tree, k, i);
    let eligible = target.eligible(i, now);
    let trial = tree.trial(i, now);
    assert!(trial.is_some() == eligible);
    if let Some(key) = trial {
        check_node(key.bytes(), i, 0);
    }
    // The receive path samples again while still holding the direction lock.
    // V2 separately checks the authorization and binding at this point.
    let checked = tick();
    kani::assume(checked >= now);
    let live = tree.admissible(i, checked);
    assert!(live == target.eligible(i, checked));
    let p = if eligible && accept && live {
        tree.commit(i, checked, true, false);
        before.step(k, checked, Action::Media(i))
    } else {
        tree.cancel();
        before.live(checked)
    };
    check_point(&tree, k, checked, p);
    kani::cover!(k == i && i < next && p.spent, "late consumed");
    kani::cover!(k == i && i < next && eligible && !accept, "late cancelled");
    kani::cover!(
        k != i && i < next && live && accept && p.late.is_some(),
        "only winner removed"
    );
    kani::cover!(
        k == i && before.late == Some(now) && !eligible,
        "expired trial"
    );
    kani::cover!(
        accept && next == 0 && i == 65535 && k == 65503 && p.late.is_some(),
        "maximum jump"
    );
    kani::cover!(
        k == i && eligible && accept && before.late == Some(checked) && !live && !p.spent,
        "expires between trial and commit"
    );
    kani::cover!(accept && k == i && i == next && p.spent, "in order");
    kani::cover!(i == LIMIT && !eligible, "past end");
}
