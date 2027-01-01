//! V2. Progress is authenticated by the caller. Echo freshness affects display only.
use super::*;

#[kani::proof]
fn v2_progress_and_display() {
    let mut fresh = Fresh {
        sent: kani::any(),
        received: kani::any(),
        authenticated: kani::any(),
        reported: kani::any(),
        used: kani::any(),
        recent: kani::any(),
        visible: kani::any(),
        initial: kani::any(),
    };
    let p = Report {
        seq: kani::any(),
        echo: kani::any(),
        next: kani::any(),
        state: kani::any(),
    };
    let (now, permit): (u64, u64) = kani::any();
    kani::assume(now <= u64::MAX - 5_000_000_000);
    let (received, state, reported) = (fresh.received, fresh.authenticated, fresh.reported);
    let (sent, recent, used) = (fresh.sent, fresh.recent, fresh.used);
    let initial = fresh.initial.filter(|&(_, d)| now < d);
    let prior = fresh.visible.filter(|&(_, d)| now < d);
    let accept = p.seq > received && p.next >= reported && p.next <= 65536 && p.state <= 4;
    let (echo, sent_at) = recent[(p.echo & 7) as usize];
    let deadline = u128::from(sent_at) + 5_000_000_000;
    let live = p.echo > 0
        && echo == p.echo
        && used <= p.echo
        && sent_at <= now
        && u128::from(now) < deadline;
    let until = deadline
        .min(u128::from(now) + 3_000_000_000)
        .min(u128::from(permit)) as u64;

    let progress = fresh.receive(p, now, permit);
    assert!(progress == accept.then_some(p.next));
    assert!(fresh.sent == sent && fresh.recent == recent);
    assert!(fresh.received == if accept { p.seq } else { received });
    assert!(fresh.reported == progress.unwrap_or(reported));
    assert!(fresh.authenticated == if accept { p.state } else { state });
    assert!(fresh.used == if accept && live { p.echo } else { used });
    let visible = if accept {
        (live && p.state > 0 && now < until).then_some((p.state, until))
    } else {
        prior
    };
    let fallback = initial.filter(|&(s, _)| !accept || (!live && s == p.state));
    assert!(fresh.initial == fallback && fresh.visible == visible);
    assert!(fresh.display() == visible.or(fallback));
    kani::cover!(
        p.next > reported
            && progress == Some(65536)
            && echo == p.echo
            && p.echo > used
            && p.state == 1
            && u128::from(now) == deadline
            && fresh.display().is_none(),
        "terminal progress at echo expiry"
    );
    kani::cover!(
        accept && p.echo == used && fresh.visible.is_some(),
        "audio reuse"
    );
    kani::cover!(
        accept && p.echo < used && echo == p.echo && fresh.visible.is_none(),
        "old echo"
    );
    kani::cover!(
        accept && live && p.state != 0 && now == permit && fresh.display().is_none(),
        "end of authorization"
    );
    kani::cover!(
        accept && !live && fresh.display().is_some(),
        "matching initial display"
    );
    kani::cover!(
        p.next < reported && p.seq > received && progress.is_none(),
        "rollback"
    );
    kani::cover!(p.seq == received && progress.is_none(), "replay");
}
