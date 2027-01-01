use super::*;

#[test]
fn distinct_deadlines_across_ring_wrap() {
    // Fill the actual ring through progress reports, with the oldest gap
    // near the end of the array. Stay inside Session::sample's time bound.
    let start = u64::MAX - 122_000_000_000;
    let base = END - 39;
    let mut tree = Tree::new([1; 48], [2; 32], &[3; 32]);
    assert!(tree.progress(base, start));
    let mut gaps = Vec::new();
    for offset in 0..32 {
        let now = start + u64::from(offset);
        let n = base + offset;
        assert!(tree.progress(n + 1, now));
        gaps.push((n, now + 500_000_000));
    }
    assert_eq!(tree.inspect(), gaps);
    for (pos, &(n, d)) in gaps.iter().enumerate() {
        assert_eq!(tree.expire(d - 1), d);
        assert!(tree.admissible(n, d - 1));
        assert!(!tree.admissible(n, d));
        let remaining = &gaps[pos + 1..];
        assert_eq!(
            tree.expire(d),
            remaining.first().map_or(u64::MAX, |&(_, t)| t)
        );
        assert_eq!(tree.inspect(), remaining);
        assert_eq!(tree.next, base + 32);
    }
}

#[test]
fn cache_leaves_and_deadlines() {
    let c = [1; 48];
    let s = [2; 32];
    let mut slots: [Slot; 32] = Default::default();
    // Direct readback for all leaf numbers. This includes the diagnostic
    // with base 43016, floor 43008, slot 8 and the synthetic deadline below.
    let until = 2_203_463_450_880;
    for n in 0..END {
        let mut label = [0; 32];
        label[..4].copy_from_slice(&(END + n).to_be_bytes());
        label[4] = c[0];
        label[5] = s[0];
        let j = n as usize % 32;
        for deadline in [0, 1, until, u64::MAX] {
            slots[j].clear();
            Cache {
                c: &c,
                s: &s,
                late: &mut slots,
                floor: n - n % 32,
                until: deadline,
            }
            .cache(n, 0, &label);
            assert!(slots[j].key.bytes() == label);
            assert_eq!((slots[j].base, slots[j].until), (Some(n), deadline));
        }
    }

    // Compare recursive expansion with independent root-to-leaf trials
    // using real derivation. Exercise both edges of every subtree height.
    let mut full = Tree::new(c, s, &[3; 32]);
    for h in 0..=16 {
        let size = 1 << h;
        for b in [0, END - size] {
            let end = b + size;
            let floor = b.max(end.saturating_sub(32));
            let mut path = Tree::new(c, s, &[3; 32]);
            let key = if h == 16 {
                path.root()
            } else {
                path.trial(b ^ size, 0).unwrap();
                assert_eq!(path.siblings[h].base, Some(b));
                path.siblings[h].key.bytes()
            };
            let mut slots: [Slot; 32] = Default::default();
            let mut window = Cache {
                c: &c,
                s: &s,
                late: &mut slots,
                floor,
                until,
            };
            window.cache(b, h, key);
            for k in floor..end {
                let slot = &slots[k as usize % 32];
                assert_eq!((slot.base, slot.until), (Some(k), until));
                assert!(slot.key.bytes() == full.trial(k, 0).unwrap().bytes());
            }
            assert_eq!(
                slots.iter().filter(|s| s.base.is_some()).count(),
                (end - floor) as usize
            );
        }
    }
}
