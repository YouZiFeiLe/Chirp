#!/usr/bin/env python3
"""Run the K1, R1, P1, V1, V2, A1 and A2 proofs, models and Rust replays."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

if __package__:
    from . import tlc
else:
    import tlc

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / "Client/apple/MLS/native"
WORK = ROOT / ".build/verification-mls"
REPORT = WORK / "results.json"
REPLAY = WORK / "rust-replay.log"
TESTS = {
    *("voice::session::tests::permit_replay::" + name for name in (
        "shared_traces", "commit_and_display_nanoseconds", "failures_close_the_session",
        "last_admissible_sample_reaches_commit", "rejected_short_permit_does_not_apply_audio",
        "authorization_consumes_anchor_and_cannot_revive",
        "malformed_replies_consume_only_identifiable_tickets",
    )),
    *("voice::session::tests::" + name for name in (
        "delivery_replay::shared_delivery_matrix", "delivery_replay::display_does_not_authorize_media",
        "capacity_before_allocation_and_cancel_after_allocation",
        "ambiguous_overlap_commits_neither_and_valid_overlap_does_not_spend_failure_budget",
        "simultaneous_duplicate_and_cancelled_authentication",
        "terminal_sender_stops_and_reports_full_width",
        "progress_prunes_while_muted_and_media_survives_missing_or_delayed_echo",
        "authenticated_progress_and_ui_have_independent_limits",
        "handoff_replay::shared_handoff_matrix",
        "handoff_replay::previous_frame_keeps_the_active_limit_at_issue",
        "handoff_replay::every_receipt_keeps_only_the_cuts_since_its_issue",
        "handoff_replay::shortened_receipts_cannot_survive_eviction_or_invalidation",
        "handoff_replay::two_callbacks_waiting_for_the_frame_recheck",
        "checked_source_ffi_uses_the_receipted_direction_and_clears_failures",
        "checked_source_previous_grace_never_inherits_new_permission",
        "rotation_audio_last_authenticated_never_restores_expired_display",
        "suspended_base_cannot_send_or_renew_even_after_intent_changes",
        "abi_ownership_capacity_and_private_plaintext",
        "queued_capture_cannot_allocate_from_a_different_round",
        "activation_rechecks_the_base_under_the_media_lock",
        "activation_samples_each_deadline_inside_the_writer",
        "grace_ends_at_the_earliest_bound_even_after_renewal_or_sleep",
        "two_switches_keep_the_gap_deadline_and_discard_the_oldest_receipts",
        "no_grace_preserves_intent_but_removal_and_replacement_clear_both_rounds",
        "in_flight_grace_cannot_cross_revocation_or_final_ffi_expiry",
        "terminal_status_retransmits_only_that_ciphertext_and_keeps_permits",
        "clock_failure_at_frame_or_final_ffi_check_is_internal",
        "random_failure_wipes_active_and_grace_before_returning_six",
        "rejected_packets_in_the_permit_gap_cannot_exhaust_the_new_direction",
        "control_and_boolean_checks_also_retire_on_internal_failure",
    )),
    *("reports::" + name for name in (
        "tests::target_history_matrix",
        "tests::target_and_roster_cannot_be_substituted",
        "tests::independent_go_vectors_both_directions_and_transpose",
        "rotation::tests::rotation_bytes_all_directions_and_control_outputs",
        "rotation::tests::authenticated_invalid_fields_discard_the_entire_supplement",
        "ledger::rollover::mandatory_conflict_after_check_precedes_even_a_higher_supplement",
        "ledger::rollover::activation_keeps_peer_order_across_the_local_row",
        "ledger::rollover::retirement_preserves_conflict_until_a_higher_row_or_new_membership",
        "ledger::rollover::supplement_conflict_hides_both_sources_and_recovery_needs_evidence",
        "ledger::tests::sent_window_age_repeated_echo_and_exhaustion",
        "ledger::tests::last_active_packet_is_spent_even_if_the_request_is_lost",
        "ledger::tests::failed_final_seal_retires_only_the_spent_direction",
        "ledger::tests::rotation_evidence_ready_first_even_when_proof_is_expired",
        "ledger::tests::candidate_floor_matrix_before_check_and_under_activation_lock",
        "ledger::tests::initial_proof_is_not_an_echo_or_a_fallback",
        "ledger::tests::permit_matrix_replay_conflict_and_higher_without_echo",
    )),
    *("room::tests::report_rounds::" + name for name in (
        "switch_replay::shared_switch_traces",
        "switch_replay::lost_requests_and_partial_active_reports_spend_only_attempted_directions",
        "switch_replay::candidate_and_supplement_retries_never_reseal_after_partial_failure",
        "rotation_native_anchors_bound_retries_and_ordinary_renewal_cannot_revive_proofs",
        "snapshot_at_49_sas_at_55_rotation_at_60_and_post_check_race",
        "aborted_higher_revision_recovery_and_membership_change",
        "last_old_permit_and_cutover_share_one_commit_boundary",
        "rotation_clock_activation_through_room_operations",
        "mute_between_permit_and_rotation_samples_respects_allocated_sequences",
        "rotation_cancellation_conflicting_retry_suspension_and_revocation",
        "rotation_decision_rejects_bypass_malformed_and_wrong_targets_after_68",
        "base_without_a_grant_at_freeze_cannot_install_later_or_claim_audio",
        "rotation_echo_traces_replace_the_initial_proofs_independently",
        "late_readies_cannot_restart_the_challenge_or_the_permit",
        "replay_and_withholding_do_not_refresh_or_poison_audio",
    )),
    *("room::tests::" + name for name in (
        "staged_and_activated_rounds_share_the_original_start_deadline",
        "changed_or_unprovable_formal_identity_retires_content_and_preparation",
        "losing_authorization_or_the_base_permit_invalidates_a_verified_addition",
        "withdrawing_the_added_peer_drops_only_the_candidate",
        "staggered_addition_keeps_only_original_receive_paths_until_the_first_deadline",
        "admission_shutdown_drops_links_even_with_live_media_handles",
        "new_roster_prunes_departures_and_rejects_identity_replacement",
    )),
    *("voice::tests::" + name for name in (
        "secret_slots_wipe_and_cannot_be_cloned_or_formatted", "join_and_boxes",
        "media_and_control_bytes", "state_traces", "every_leaf_once_and_terminal_late_cache",
        "exhaustive_four_leaf_orders_and_mixed_full_depth", "echo_history_is_bounded_and_monotone",
    )),
    "voice::tree::tests::cache_leaves_and_deadlines",
    "voice::tree::tests::late_commit_preserves_all_other_slots",
    "voice::tree::tests::distinct_deadlines_across_ring_wrap",
    "voice::tree::maximum_jump_shares_the_trial_path",
    "voice::progress::status_sequence_never_wraps",
}
KANI = "0.69.0"
TOOLCHAIN = "beta-2026-12-22"
Z3 = "4.15.4"
Z3_HARNESS = "voice::session::proofs::p1_visible_milliseconds"
Z3_ARCHIVES = {
    ("Darwin", "arm64"): ("arm64-osx-13.7.6", "8bb3439772cafd75240d61abf255e89122850bab93563d1283b048359ab4e88f"),
    ("Darwin", "x86_64"): ("x64-osx-13.7.6", "2e36c8128781f3222099ef629a7aeb694dcc9b49531d4195128f610bd2d135c9"),
    ("Linux", "aarch64"): ("arm64-glibc-2.34", "9e832578e28d9ed51a79b97948728a874854a3c38ee49e7aae05e7d6e0e93508"),
    ("Linux", "x86_64"): ("x64-glibc-2.39", "a41b690e89c343931471506cdc6d957b6044a200fd2d240cc017432afdff7d3e"),
}
TOOLS = {
    "kani": KANI,
    "rustc": "1.102.0-beta.1 (0330530c0 2026-12-21)",
    "cbmc": "6.11.0 (cbmc-6.11.0)",
}

# Full name -> (unwind bound, required covers). Never accept an empty selection.
HARNESSES = {
    "reports::ledger::proofs::k1_reserve_advances_or_stops": (33, 5),
    "reports::proofs::k1_nonce_encoding_and_injectivity": (33, 3),
    "reports::proofs::r1_peers_in_roster_order": (11, 2),
    "reports::proofs::r1_allowed_and_validate": (33, 5),
    "reports::proofs::r1_set_local_revision": (33, 7),
    "reports::ledger::proofs::r1_floor_preserves_highest_revision_and_conflicts": (33, 8),
    "reports::ledger::proofs::r1_ledger_commits_only_successful_writes": (49, 9),
    "voice::session::proofs::p1_clock_sample": (33, 5),
    "voice::session::proofs::p1_claim_and_cancel": (33, 5),
    "voice::session::proofs::p1_permit_deadline": (33, 7),
    "voice::session::proofs::p1_commit_boundaries": (33, 8),
    "voice::session::proofs::p1_authorization": (33, 8),
    Z3_HARNESS: (33, 5),
    "voice::ratchet::proofs::v1_initial_and_allocate": (33, 3),
    "voice::ratchet::proofs::v1_media": (33, 5),
    "voice::ratchet::proofs::v1_progress": (33, 4),
    "voice::ratchet::proofs::v1_expiry_and_cancellation": (33, 2),
    "voice::ratchet::proofs::v1_late_set_fits_ring": (33, 2),
    "voice::tree::proofs::v1_tree_origin": (49, 1),
    "voice::tree::proofs::v1_future_partition": (33, 2),
    "voice::tree::proofs::v1_skipped_partition": (33, 3),
    "voice::tree::proofs::v1_advance_level": (33, 4),
    "voice::tree::proofs::v1_advance_future": (18, 4),
    "voice::tree::proofs::v1_descend_level": (65, 2),
    "voice::tree::proofs::v1_forward_trial": (33, 3),
    "voice::tree::proofs::v1_cancel": (33, 3),
    "voice::tree::proofs::v1_cache_induction": (65, 5),
    "voice::tree::proofs::v1_slot_clear": (33, 1),
    "voice::tree::proofs::v1_expire_slot": (33, 3),
    "voice::tree::proofs::v1_expire": (33, 3),
    "voice::tree::proofs::v1_tree_operations": (33, 15),
    "voice::session::proofs::v2_receive_commit": (33, 8),
    "voice::progress::proofs::v2_progress_and_display": (33, 7),
    "reports::ledger::proofs::v2_strict_report_echo": (33, 5),
    "reports::ledger::proofs::k1_send_spends_each_attempt": (33, 7),
    "reports::ledger::proofs::r1_merge_rechecks_the_live_floor": (49, 11),
    "reports::ledger::proofs::r1_activation_orders_ready_and_supplement": (49, 10),
    "reports::ledger::proofs::r1_peer_display_requires_evidence": (33, 6),
    "reports::rotation::proofs::a1_rotation_limits": (33, 15),
    "voice::session::proofs::a1_first_grant_at_commit": (33, 9),
    "voice::session::proofs::a2_receipt_limits_and_generation": (33, 8),
    "voice::session::proofs::a2_receipt_history": (33, 6),
}

# No unlisted replacements, including inside the tree proofs.
DISCARD = {"< Secret as Zeroize > :: zeroize": "discard"}
STAGES = {**DISCARD, "Tree :: trial_future": "stage_leaf", "Tree :: advance_future": "stage_gaps"}
STUBS = {
    "voice::tree::proofs::v1_tree_origin": {"Secret :: derive": "derive_root"},
    "voice::tree::proofs::v1_descend_level": {"split": "derive_children"},
    "voice::tree::proofs::v1_cache_induction": {"split": "derive_children"},
    "voice::tree::proofs::v1_forward_trial": {"Slot :: descend": "one_level"},
    "voice::tree::proofs::v1_advance_future": {**DISCARD, "Cache :: cache": "Cache :: observe_cache"},
    "voice::tree::proofs::v1_cancel": DISCARD,
    "voice::tree::proofs::v1_expire": DISCARD,
    "voice::tree::proofs::v1_tree_operations": STAGES,
}

# Only these reviewed library checks can be unreachable. No project assertions.
UNREACHABLE = {
    "std::fmt::Arguments::<'_>::from_str.panic.1",
    "std::ptr::const_ptr::<impl *const ()>::is_aligned_to.panic.1",
    "std::alloc::Layout::max_size_for_alignment.panic.1",
    "core::num::<impl usize>::abs_diff.panic.1",
    "core::num::<impl usize>::abs_diff.panic.2",
    "kani::rustc_intrinsics::ptr_offset_from::<()>.assertion.1",
    *(f"kani::rustc_intrinsics::ptr_offset_from::<()>.panic.{i}" for i in range(1, 5)),
}
LEDGER_VEC_CHECKS = {
    "std::alloc::Layout::repeat_packed.panic.1",
    "std::alloc::Global::grow_impl_runtime.panic.1",
}
HARNESS_LIBRARY_CHECKS = {
    "voice::session::proofs::a2_receipt_history": {"std::fmt::Arguments::<'_>::from_str.panic.1"},
    "reports::ledger::proofs::r1_merge_rechecks_the_live_floor": LEDGER_VEC_CHECKS,
    "reports::ledger::proofs::r1_activation_orders_ready_and_supplement": LEDGER_VEC_CHECKS,
    "reports::ledger::proofs::k1_send_spends_each_attempt": LEDGER_VEC_CHECKS | {
        "alloc::raw_vec::RawVecInner::grow_amortized.panic.1",
    },
    "voice::tree::proofs::v1_descend_level": {"core::ub_checks::is_valid_allocation_size.panic.1"},
    "voice::tree::proofs::v1_forward_trial": {"core::num::<impl isize>::overflowing_neg.panic.1"},
    "voice::tree::proofs::v1_expire": {
        f"kani::rustc_intrinsics::ptr_offset_from::<u8>.panic.{i}" for i in range(1, 5)
    },
}

# Kani asserts that each of these operations is never executed.
GUARDS = {
    "std::panic::Location::<'_>::caller.unsupported_construct.1",
    "core::panicking::panic_nounwind_fmt::runtime.unsupported_construct.1",
    "std::alloc::handle_alloc_error::rt_error.unsupported_construct.1",
    "kani::mem::cbmc::same_allocation.unsupported_construct.1",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_kani_settings(report):
    require(report["schema_version"] == "0.1.0" and report["tools"] == TOOLS,
            f"unexpected schema or tools: {report['tools']}")
    require(report["run_state"] == "COMPLETE" and report["outcome"]["kind"] == "COMPLETED",
            "incomplete Kani run")
    config = report["configuration"]
    flags = config["checks"]
    for flag in ("memory_safety", "overflow", "unwinding", "undefined_function", "assertion_reach_checks"):
        require(flags[flag], f"disabled check: {flag}")
    require(not (flags["ignore_global_asm"] or flags["prove_safety_only"] or config["cbmc_args"]),
            "unexpected verification options")


def check_proof_settings(h):
    name = h["name"]
    bound, _ = HARNESSES[name]
    attrs = h["attributes"]
    stubs = STUBS.get(name, {})
    require(len(attrs["stubs"]) == len(stubs)
            and all({"original": src, "replacement": dst} in attrs["stubs"] for src, dst in stubs.items()),
            f"{name}: unexpected stubs: {attrs['stubs']}")
    require(h["crate_name"] == "chirp_mls_native" and h["resolved_unwind"] == bound
            and h["resolved_solver"] == ("z3" if name == Z3_HARNESS else "cadical")
            and attrs["kind"] == "Proof"
            and not (attrs["should_panic"] or attrs["verified_stubs"]),
            f"{name}: unexpected proof configuration")
    require(not (h["warnings"] or h["warnings_truncated"]), f"{name}: unexpected Kani warnings")
    for guard in h["unsupported_constructs"]:
        require(guard["id"] in GUARDS and guard["status"] == "SUCCESS",
                f"{name}: review unsupported operation {guard['id']} ({guard['status']})")
    checks = h["checks"]
    allowed = UNREACHABLE if name.startswith(("reports::", "voice::tree::", "voice::progress::")) else set()
    unexpected = set(checks["unreachable"]) - allowed - HARNESS_LIBRARY_CHECKS.get(name, set())
    require(not unexpected, f"{name}: unexpected unreachable checks: {unexpected}")


def check_report(report):
    check_kani_settings(report)
    selection = report["harness_selection"]
    names = [h["name"] for h in report["harnesses"]]
    require(not selection["unmatched_filters"] and selection["matched_count"] == len(HARNESSES)
            and sorted(names) == sorted(HARNESSES), f"unexpected harness selection: {names}")
    for h in report["harnesses"]:
        name = h["name"]
        _, count = HARNESSES[name]
        require(h["outcome"] == {"kind": "COMPLETED", "verdict": "SUCCESS"}, f"{name}: {h['outcome']}")
        check_proof_settings(h)
        require(not h["n_failed"] and not h["failed_properties"], f"{name}: inspect {REPORT}")
        checks = h["checks"]
        require(checks["success"] > 0 and checks["total"] == checks["success"] + len(checks["unreachable"])
                and not any(v for k, v in checks.items() if k not in ("total", "success", "unreachable")),
                f"{name}: unresolved checks: {checks}")
        covers = h["covers"]
        expected = {f"{name}.cover.{i}" for i in range(1, count + 1)}
        require(covers["total"] == len(covers["satisfied"]) == count and set(covers["satisfied"]) == expected
                and not any(v for k, v in covers.items() if k not in ("total", "satisfied")),
                f"{name}: missing covers: {covers}")
    summary = report["summary"]
    require(summary["successful"] == summary["total"] == len(HARNESSES) and summary["failed"] == 0
            and summary["checks_total"] == sum(h["checks"]["total"] for h in report["harnesses"])
            and summary["checks_success"] == sum(h["checks"]["success"] for h in report["harnesses"])
            and summary["covers_total"] == summary["covers_satisfied"] == sum(c for _, c in HARNESSES.values()),
            f"unexpected summary: {summary}")


def artifact(name, url, expected, install):
    path = WORK / name
    if path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == expected:
        return path
    require(install, f"missing or modified {name}, run verify.py --setup")
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        dest = Path(tmp) / name
        subprocess.run(["curl", "--proto", "=https", "--fail", "--silent", "--show-error",
                        "--location", "--retry", "3", "--max-time", "180", "-o", dest, url], check=True)
        require(hashlib.sha256(dest.read_bytes()).hexdigest() == expected, f"SHA-256 mismatch: {name}")
        dest.replace(path)
    return path


def z3_backend(install):
    system = platform.system(), platform.machine()
    require(system in Z3_ARCHIVES, f"no pinned Kani Z3 backend for {system}")
    target, sha = Z3_ARCHIVES[system]
    name = f"z3-{Z3}-{target}"
    url = f"https://github.com/Z3Prover/z3/releases/download/z3-{Z3}/{name}.zip"
    archive = artifact(f"{name}.zip", url, sha, install)
    binary = WORK / "bin/z3"
    with zipfile.ZipFile(archive) as package:
        expected = package.read(f"{name}/bin/z3")
    if install:
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            dest = Path(tmp) / "z3"
            dest.write_bytes(expected)
            dest.chmod(0o755)
            dest.replace(binary)
    require(binary.is_file() and binary.read_bytes() == expected, "missing or modified local Z3")
    version = subprocess.check_output([binary, "--version"], text=True).strip()
    require(version == f"Z3 version {Z3} - 64 bit", f"unexpected Z3: {version}")


def setup_kani():
    # Keep the release toolchain and global Cargo bin directory unchanged.
    subprocess.run(["cargo", "install", "--locked", "--root", WORK,
                    "--version", KANI, "kani-verifier"], check=True)
    subprocess.run(["rustup", "toolchain", "install", TOOLCHAIN, "--profile", "minimal",
                    "--no-self-update"], check=True)
    rustc = subprocess.check_output(["rustup", "which", "--toolchain", TOOLCHAIN, "rustc"], text=True)
    subprocess.run(["cargo", "kani", "setup", "--use-local-toolchain", Path(rustc.strip()).parents[1]],
                   check=True)


def digest(paths):
    digest = hashlib.sha256()
    for path in paths:
        digest.update(path.relative_to(ROOT).as_posix().encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def source_inputs():
    paths = [ROOT / "rust-toolchain.toml", NATIVE / "Cargo.toml", NATIVE / "Cargo.lock",
             NATIVE / "include/ChirpMLSNative.h"]
    return paths + sorted((NATIVE / "src").rglob("*.rs"))


def model_inputs():
    paths = [ROOT / "docs/voice-frame-ratchet-vectors.json", ROOT / "docs/voice-frame-state-vectors.json"]
    # All include_bytes! / include_str! inputs in the native test build.
    paths.extend(ROOT / "internal/identity/testdata" / name for name in ("nist.cbor", "v6.cbor"))
    vectors = ROOT / "internal/testv6/testdata/room-security-v1"
    paths.extend(vectors / name for name in ("reports.json", "three.json", "rotation.json", "rotation-clock.json"))
    for pattern in ("*.rs", "*-traces.json", "*.tla", "*.cfg", "*.py"):
        paths.extend(sorted(tlc.HERE.glob(pattern)))
    return paths


def source_digest():
    return digest(source_inputs())


def model_digest():
    return digest(model_inputs())


def kani_command(manifest, target, report):
    return ["cargo", "kani", *manifest, "--lib", "--target-dir", target,
            "--default-unwind", "33", "--output-format", "terse",
            "-Z", "stubbing", "-Z", "unstable-options", "--harness-timeout", "900s",
            "-Z", "export-json", "--export-json", report]


def run_kani(manifest):
    subprocess.run(kani_command(manifest, WORK / "target", REPORT), check=True)
    report = json.loads(REPORT.read_text(encoding="utf-8"))
    check_report(report)
    total = sum(count for _, count in HARNESSES.values())
    print(f"PASS {report['target']}: {len(HARNESSES)} harnesses, {total} covers. {REPORT.relative_to(ROOT)}",
          flush=True)


# Optional controls for symbolic slot selection. Each edit must fail specific
# project assertions. A compiler failure, timeout or missing cover is not evidence.
CACHE_WRITE = "self.late[b as usize % 32].put(b, key, self.until);"
MUTATIONS = {
    "cache-byte": ("v1_cache_induction", CACHE_WRITE,
                   "let mut corrupted = [0; 32];\n"
                   "            corrupted.copy_from_slice(key);\n"
                   "            corrupted[31] ^= 1;\n"
                   "            self.late[b as usize % 32].put(b, &corrupted, self.until);",
                   {"slot.key.bytes() == node(n, 0)"}),
    "cache-residue": ("v1_cache_induction", CACHE_WRITE,
                      "self.late[(b as usize + 1) % 32].put(b, key, self.until);",
                      {"slot.base == expected.map(|(n, _)| n)", "slot.until == until"}),
    "commit-slot": ("v1_tree_operations", "self.late[i as usize % 32].clear();",
                    "self.late[(i as usize + 1) % 32].clear();",
                    {"t.admissible(k, now) == p.eligible(k, now)"}),
}


def check_mutation(report, name):
    harness, _, _, expected = MUTATIONS[name]
    check_kani_settings(report)
    selection = report["harness_selection"]
    require(not selection["unmatched_filters"] and selection["requested_filters"] == [harness]
            and selection["matched_count"] == len(report["harnesses"]) == 1,
            f"{name}: incomplete negative control")
    h = report["harnesses"][0]
    require(h["name"] == f"voice::tree::proofs::{harness}", f"{name}: wrong proof")
    check_proof_settings(h)
    failures = h["failed_properties"]
    checks = h["checks"]
    # A failed assertion can block later covers, but every cover must still
    # have a conclusive result. Only the clean proof may certify reachability.
    covers = h["covers"]
    count = HARNESSES[h["name"]][1]
    observed = covers["satisfied"] + covers["unsatisfiable"]
    require(covers["total"] == len(observed) == count
            and set(observed) == {f"{h['name']}.cover.{i}" for i in range(1, count + 1)}
            and not any(v for k, v in covers.items() if k not in ("total", "satisfied", "unsatisfiable")),
            f"{name}: incomplete control covers")
    require(h["outcome"] == {"kind": "COMPLETED", "verdict": "FAILURE"}
            and checks["total"] == checks["success"] + len(checks["unreachable"]) + len(failures)
            and not any(v for k, v in checks.items() if k not in ("total", "success", "unreachable", "failure"))
            and sorted(checks["failure"]) == sorted(p["id"] for p in failures)
            and h["n_failed"] == len(failures) == len(expected)
            and all(p["file"] == "src/voice/tree/proofs.rs" and p["status"] == "FAILURE" for p in failures)
            and {p["description"] for p in failures} == {"assertion failed: " + s for s in expected},
            f"{name}: expected the tree assertions to fail, got {failures}")
    summary = report["summary"]
    require(summary["total"] == summary["failed"] == 1 and summary["successful"] == 0
            and summary["checks_total"] == checks["total"] and summary["checks_success"] == checks["success"]
            and summary["covers_total"] == count and summary["covers_satisfied"] == len(covers["satisfied"]),
            f"{name}: inconsistent control summary")


def run_mutations():
    for name, (harness, old, new, _) in MUTATIONS.items():
        print(f"Checking negative control {name} ...", flush=True)
        report = WORK / f"{name}.json"
        with tempfile.TemporaryDirectory(dir=WORK) as tmp:
            root = Path(tmp)
            native = root / NATIVE.relative_to(ROOT)
            # Copy exactly the digested inputs, excluding local builds and old reports.
            for src in source_inputs() + model_inputs():
                dest = root / src.relative_to(ROOT)
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(src, dest)
            tree = native / "src/voice/tree.rs"
            source = tree.read_text(encoding="utf-8")
            require(source.count(old) == 1, f"{name}: mutation site changed")
            tree.write_text(source.replace(old, new), encoding="utf-8")
            target = root / "target"
            cmd = kani_command(["--manifest-path", native / "Cargo.toml"], target, report)
            with (WORK / f"{name}.log").open("w", encoding="utf-8") as log:
                result = subprocess.run([*cmd, "--harness", harness], cwd=root, timeout=1200,
                                        env={**os.environ, "CARGO_INCREMENTAL": "0", "CARGO_TARGET_DIR": str(target)},
                                        stdout=log, stderr=subprocess.STDOUT)
            require(result.returncode == 1, f"{name}: unexpected Kani exit {result.returncode}")
            check_mutation(json.loads(report.read_text(encoding="utf-8")), name)
        print(f"PASS {name}: detected by {harness}.", flush=True)


def check_replay(log):
    names = re.findall(r"^test (\S+) \.\.\. ok$", log, re.MULTILINE)
    require(sorted(names) == sorted(TESTS), f"unexpected replay tests: {names}")
    require(f"test result: ok. {len(TESTS)} passed; 0 failed; 0 ignored; 0 measured;" in log,
            "incomplete Rust replays")


def run_replay(manifest):
    # A scratch copy and the main checkout can share a package fingerprint
    # while including different JSON files. Keep the acceptance build local
    # to this checkout and do not reuse incremental compiler state.
    with REPLAY.open("w", encoding="utf-8") as log:
        subprocess.run(["cargo", "test", "--locked", *manifest, "--lib", "--target-dir",
                        WORK / "replay-target", "--", "--format", "pretty", "--exact", *sorted(TESTS)],
                       env={**os.environ, "CARGO_INCREMENTAL": "0"}, check=True, timeout=1200,
                       stdout=log, stderr=subprocess.STDOUT)
    check_replay(REPLAY.read_text(encoding="utf-8"))
    print(f"PASS {len(TESTS)} Rust replay tests. {REPLAY.relative_to(ROOT)}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--setup", action="store_true", help="install pinned tools before running")
    parser.add_argument("--only", choices=["kani", "tlc", "replay"], help="run one check for local development")
    parser.add_argument("--mutations", action="store_true", help="also check three isolated V1 mutations after Kani")
    args = parser.parse_args()
    if args.mutations and args.only not in (None, "kani"):
        parser.error("--mutations requires the positive Kani run")
    os.chdir(ROOT)
    WORK.mkdir(parents=True, exist_ok=True)
    os.environ.setdefault("CARGO_HOME", str(ROOT / ".build/cargo-home"))
    os.environ["CARGO_TARGET_DIR"] = str(WORK / "target")
    os.environ["KANI_HOME"] = str(WORK / "kani")
    os.environ["PATH"] = str(WORK / "bin") + os.pathsep + os.environ["PATH"]
    outputs = {"kani": [REPORT], "tlc": [WORK / f"{name}.log" for name in tlc.MODELS], "replay": [REPLAY]}
    if args.mutations:
        outputs["kani"].extend(WORK / f"{name}.{ext}" for name in MUTATIONS for ext in ("json", "log"))
    selected = [args.only] if args.only else list(outputs)
    for kind in selected:
        for path in outputs[kind]:
            path.unlink(missing_ok=True)
    if "kani" in selected:
        if args.setup:
            setup_kani()
        require((WORK / "bin/cargo-kani").is_file(), "first run: python3 verification/mls/verify.py --setup")
        z3_backend(args.setup)
    if "tlc" in selected:
        artifact(tlc.JAR, tlc.URL, tlc.SHA256, args.setup)
    before = source_digest(), model_digest()
    print(f"Native inputs SHA-256: {before[0]}\nModels and traces SHA-256: {before[1]}", flush=True)
    manifest = ["--manifest-path", NATIVE / "Cargo.toml"]
    if "kani" in selected:
        # cargo kani has no --locked option. Resolve the lock first, then stay offline.
        subprocess.run(["cargo", "fetch", "--locked", *manifest], check=True)
        os.environ["CARGO_NET_OFFLINE"] = "true"
        run_kani(manifest)
        if args.mutations:
            run_mutations()
    if "replay" in selected:
        run_replay(manifest)
    if "tlc" in selected:
        tlc.run(WORK)
    require((source_digest(), model_digest()) == before, "inputs changed during verification")
    print(f"PASS {' + '.join(selected)}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, subprocess.SubprocessError) as error:
        sys.exit(f"Verification failed: {error}\nInspect logs in {WORK}")
