"""Preserve the shared boundary cases and reject incomplete or altered verification reports."""

import copy
import json
import unittest

import tlc
from verify import (MUTATIONS, REPLAY, REPORT, TESTS, WORK, Z3_HARNESS,
                    check_mutation, check_replay, check_report)


class VerificationResults(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.report = json.loads(REPORT.read_text(encoding="utf-8"))
        check_report(cls.report)

    def test_rejects_incomplete_or_unreviewed_results(self):
        guarded = next(i for i, h in enumerate(self.report["harnesses"]) if h["unsupported_constructs"])
        for path, value in [
            (("harnesses",), []),
            (("harnesses",), self.report["harnesses"][:-1]),
            (("run_state",), "INCOMPLETE"),
            (("tools", "kani"), "other"),
            (("configuration", "checks", "unwinding"), False),
            (("configuration", "checks", "assertion_reach_checks"), False),
            (("harnesses", 0, "resolved_unwind"), 1),
            (("harnesses", 0, "outcome", "kind"), "TIMED_OUT"),
            (("harnesses", 0, "attributes", "stubs"), ["unexpected"]),
            (("harnesses", 0, "checks", "undetermined"), ["unknown"]),
            (("harnesses", 0, "checks", "unreachable"), ["reports::proofs::assertion.1"]),
            (("harnesses", guarded, "unsupported_constructs", 0, "status"), "FAILURE"),
        ]:
            with self.subTest(path=path):
                report = copy.deepcopy(self.report)
                target = report
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = value
                with self.assertRaises(ValueError):
                    check_report(report)

    def test_unsatisfiable_cover_even_if_kani_succeeds(self):
        report = copy.deepcopy(self.report)
        covers = report["harnesses"][0]["covers"]
        covers["unsatisfiable"].append(covers["satisfied"].pop())
        report["summary"]["covers_satisfied"] -= 1
        with self.assertRaisesRegex(ValueError, "missing covers"):
            check_report(report)

    def test_expected_solver_for_wide_division(self):
        report = copy.deepcopy(self.report)
        harness = next(h for h in report["harnesses"] if h["name"] == Z3_HARNESS)
        harness["resolved_solver"] = "cadical"
        with self.assertRaisesRegex(ValueError, "unexpected proof configuration"):
            check_report(report)

    def test_tree_contracts_cannot_be_removed_or_substituted(self):
        for replacement in ([], [{"original": "split", "replacement": "different"}]):
            report = copy.deepcopy(self.report)
            harness = next(h for h in report["harnesses"] if h["name"].endswith("::v1_cache_induction"))
            harness["attributes"]["stubs"] = replacement
            with self.assertRaisesRegex(ValueError, "unexpected stubs"):
                check_report(report)

    def test_library_exceptions_are_harness_specific(self):
        report = copy.deepcopy(self.report)
        harness = next(h for h in report["harnesses"] if h["name"].endswith("::r1_merge_rechecks_the_live_floor"))
        # Only K1's output vector uses this reviewed growth path.
        checks = harness["checks"]
        self.assertIn("std::alloc::Layout::repeat_packed.panic.1", checks["unreachable"])
        checks["unreachable"][0] = "alloc::raw_vec::RawVecInner::grow_amortized.panic.1"
        with self.assertRaisesRegex(ValueError, "unexpected unreachable checks"):
            check_report(report)

    def test_tree_controls_require_the_expected_failed_assertions(self):
        for name, (proof, _, _, expected) in MUTATIONS.items():
            with self.subTest(mutation=name):
                report = copy.deepcopy(self.report)
                h = next(h for h in report["harnesses"] if h["name"].endswith("::" + proof))
                report["harnesses"] = [h]
                report["harness_selection"].update(requested_filters=[proof], matched_count=1)
                # Neither a successful proof nor an unrelated failure suffices.
                with self.assertRaisesRegex(ValueError, "expected the tree assertions"):
                    check_mutation(report, name)
                h["outcome"]["verdict"] = "FAILURE"
                h["n_failed"] = len(expected)
                h["checks"]["success"] -= len(expected)
                h["failed_properties"] = [
                    {"id": f"test.{i}", "file": "src/voice/tree/proofs.rs",
                     "status": "FAILURE", "description": "assertion failed: " + message}
                    for i, message in enumerate(sorted(expected))
                ]
                h["checks"]["failure"] = [p["id"] for p in h["failed_properties"]]
                h["covers"]["unsatisfiable"].append(h["covers"]["satisfied"].pop())
                report["summary"].update(total=1, successful=0, failed=1, checks_total=h["checks"]["total"],
                                         checks_success=h["checks"]["success"], covers_total=h["covers"]["total"],
                                         covers_satisfied=len(h["covers"]["satisfied"]))
                check_mutation(report, name)
                for target, key, invalid, error in [
                    (h["failed_properties"][0], "description", "unwinding assertion", "expected the tree assertions"),
                    (h["failed_properties"][0], "file", "src/other.rs", "expected the tree assertions"),
                    (h["attributes"], "stubs", [], "unexpected stubs"),
                    (h, "resolved_solver", "other", "unexpected proof configuration"),
                    (h["covers"], "unknown", ["unexpected"], "incomplete control covers"),
                    (report["summary"], "failed", 0, "inconsistent control summary"),
                ]:
                    original = target[key]
                    target[key] = invalid
                    with self.assertRaisesRegex(ValueError, error):
                        check_mutation(report, name)
                    target[key] = original
                report["configuration"]["checks"]["unwinding"] = False
                with self.assertRaisesRegex(ValueError, "disabled check"):
                    check_mutation(report, name)

    def test_model_completion_and_witnesses(self):
        for name, (initial, generated, distinct, depth, witnesses) in tlc.MODELS.items():
            log = (WORK / f"{name}.log").read_text(encoding="utf-8")
            tlc.check(name, log)
            changes = [
                ("with 1 worker ", "with 2 workers "),
                (f"initial states: {initial} ", "initial states: 0 "),
                ("No error has been found.", "Error"),
                (f"{generated} states generated,", "0 states generated,"),
                (f"{distinct} distinct states found,", "1 distinct states found,"),
                ("0 states left on queue.", "1 states left on queue."),
                (f"search is {depth}.", "search is 0."),
                ("STARTMSG 2186:0", "STARTMSG 2186:1"),
            ]
            for witness in witnesses:
                changes.append((f'<<"{tlc.witness_group(name)}", "{witness}">>', ""))
            for old, new in changes:
                with self.subTest(model=name, change=old):
                    self.assertIn(old, log)
                    with self.assertRaises(ValueError):
                        tlc.check(name, log.replace(old, new))

    def test_rust_replays_must_actually_run(self):
        log = REPLAY.read_text(encoding="utf-8")
        check_replay(log)
        changes = [(f"test {name} ... ok", f"test {name} ... ignored") for name in TESTS]
        for old, new in changes + [("0 ignored", "1 ignored"), ("0 failed", "1 failed")]:
            with self.subTest(change=old):
                self.assertIn(old, log)
                with self.assertRaises(ValueError):
                    check_replay(log.replace(old, new))

    def test_target_table_has_no_unused_or_duplicate_positive(self):
        table = json.loads((tlc.HERE / "target-traces.json").read_text(encoding="utf-8"))
        self.assertEqual(table["oldRevision"], 4)
        self.assertEqual(table["rosters"], [[1], [1, 2], [1, 3], [1, 2, 3]])
        self.assertEqual(table["revisions"], list(range(1, 7)))
        self.assertCountEqual(table["kinds"], ["first", "add", "rotate", "wrongBase", "rebuild"])
        seen = set()
        for before, live, after, kind, revisions in table["accepted"]:
            self.assertIn(before, table["rosters"] + [[]])
            self.assertIn(after, table["rosters"])
            self.assertIn(kind, ("first", "add", "rotate", "rebuild"))
            self.assertIs(type(live), bool)
            self.assertTrue(before or not live)
            self.assertTrue(revisions)
            for revision in revisions:
                self.assertIn(revision, table["revisions"])
                key = (tuple(before), live, tuple(after), kind, revision)
                self.assertNotIn(key, seen)
                seen.add(key)
        self.assertEqual(len(seen), 34)

    def test_first_grant_threshold_and_fixed_anchors(self):
        corpus = json.loads((tlc.HERE / "switch-traces.json").read_text(encoding="utf-8"))
        cases = {c["name"]: c["steps"] for c in corpus["cases"]}
        self.assertEqual(len(cases), len(corpus["cases"]))
        self.assertEqual((len(cases), sum(map(len, cases.values()))), (29, 241))
        for ms, grant, send, proof in [(999, 0, 0, 0), (1000, 0, 0, 0), (1001, 3000, 1, 2900)]:
            steps = cases[f"left-{ms}"]
            self.assertEqual(steps[:-2], cases["left-1000"][:-2])
            self.assertEqual(steps[-2], [3000-ms, "activate", 0, 2, grant, 2900, send, proof, -1])
            self.assertEqual(steps[-1], [3001-ms, "renew", 0, 2, 6001-ms, 2900, 1, proof, -1])
        retry = cases["frozen-retries"]
        for op, times in [("challenge", [50, 300]), ("freeze", [200, 400]), ("anchor", [500, 600])]:
            self.assertEqual([r[0] for r in retry if r[1] == op], times)
        self.assertEqual(retry[-4], [610, "activate", 0, 2, 3200, 1500, 1, 1500, -1])
        self.assertEqual(cases["late-failure"][6:8], [
            [1, "foreign", -1, 1, 3000, 0, 1, 0, -1],
            [2, "wrong", -1, 0, 0, 0, 0, 0, -1],
        ])

    def test_previous_receipt_does_not_inherit_a_renewal(self):
        corpus = json.loads((tlc.HERE / "handoff-traces.json").read_text(encoding="utf-8"))
        cases = {tuple(row[:5]): row[5] for row in corpus["cases"]}
        self.assertEqual(len(cases), len(corpus["cases"]))
        self.assertEqual(cases["short", "host", "renew", 100000, 100000], [0, 1, 3, 1, 0, 1, 150])
        self.assertEqual(cases["short", "ffi", "renew", 100000, 249000], [0, 1, 3, 1, 0, 1, 1])
        self.assertEqual(cases["short", "ffi", "renew", 100000, 249999], [0, 1, 3, 1, 2, 0, 0])
        for cut in ("ffi", "host"):
            self.assertEqual(cases["short", cut, "renew", 100000, 250000], [0, 1, 3, 0, 2, 0, 0])
        self.assertEqual(cases["current", "ffi", "renew", 100000, 250000], [0, 1, 3, 1, 0, 2, 2750])
        self.assertEqual(cases["gap", "host", "renew", 500000, 999001], [0, 1, 3, 1, 2, 0, 0])
        self.assertEqual(cases["old", "afterShorten", "renew", 100000, 100000], [0, 1, 3, 1, 0, 1, 150])
        self.assertEqual(cases["rx", "afterShorten", "renew", 100000, 249999], [0, 1, 3, 1, 2, 0, 0])
        for mode in ("old", "gap", "rx"):
            self.assertEqual(cases[mode, "afterShorten", "renew", 100000, 250000], [0, 1, 3, 0, 2, 0, 0])
        self.assertEqual(cases["tx", "afterShorten", "renew", 100000, 250000], [0, 1, 33, 0, -1, 0, 0])

    def test_permit_cleanup_and_receipt_boundaries(self):
        corpus = json.loads((tlc.HERE / "permit-traces.json").read_text(encoding="utf-8"))
        cases = {c["name"]: c["steps"] for c in corpus["cases"]}
        self.assertEqual((len(cases), sum(map(len, cases.values()))), (12, 97))
        sweep = cases["sweep-and-replace-anchor"]
        self.assertEqual([r["at"] for r in sweep if r["op"] == "authBegin"], [500, 600])
        self.assertEqual([(r["at"], r["expect"]) for r in sweep if r["op"] == "sweep"], [
            (1499, [0, 1, 2, 1500, 0, 2600]),
            (1500, [0, 0, 0, 0, 0, 2600]),
            (2600, [-1, 0, 0, 0, 0, 0]),
        ])
        self.assertEqual(cases["sweep-grace-only"][-1],
                         {"at": 1500, "op": "sweep", "expect": [0, 2, 2, 0, 0, 7000]})
        self.assertEqual([(row["at"], row["source"]) for row in cases["cut-then-renew"] if row["op"] == "check"],
                         [(100, [1, 150]), (250, [0, 0])])
        invalid = cases["invalid-replacement"]
        self.assertEqual([(row["round"], row["expect"][:3]) for row in invalid if row.get("state") == 5],
                         [(2, [-1, 1, 1]), (1, [-1, 1, 0])])

    def test_unbinding_at_sample_and_after_commit(self):
        corpus = json.loads((tlc.HERE / "delivery-traces.json").read_text(encoding="utf-8"))
        cases = {(op, mask, cut): want for op, mask, cut, want in corpus["cases"]}
        self.assertEqual(len(cases), len(corpus["cases"]))
        # Keep the minimal regression input: the first frame in a new tree.
        self.assertEqual(corpus["shapes"]["next"], [0, 0, [], 1, []])
        for winner in (1, 2):
            self.assertEqual(cases["rx", winner, "sample"], [2, 0, 0, 0])
            self.assertEqual(cases["rx", winner, "after"], [2, winner, 0, 0])
            self.assertEqual(cases["rx", winner, "ffi"], [2, winner, 0, 0])
            self.assertEqual(cases["rx", winner, "pass"], [0, winner, winner, 0])
        self.assertEqual(cases["rx", 2, "activeLive"], [0, 2, 2, 0])
        self.assertEqual(cases["rx", 2, "activeEnd"], [2, 0, 0, 0])

    def test_cutoff_pair_differs_only_at_the_last_sample(self):
        corpus = json.loads((tlc.HERE / "permit-traces.json").read_text(encoding="utf-8"))
        cases = {c["name"]: c["steps"] for c in corpus["cases"]}
        self.assertEqual(len(cases), len(corpus["cases"]))
        late = cases["renew-at-expiry"]
        early = cases["renew-before-expiry"]
        self.assertEqual(late[:-1], early[:-1])
        self.assertEqual([row["at"] for row in late], [0, 0, 500, 600, 1000, 1900, 1999])
        for row, done, expected in [(late[-1], 2000, [-1, 0, 0, 0]), (early[-1], 1999, [0, 1, 0, 4900])]:
            self.assertEqual(row["done"], done)
            self.assertEqual(row["expect"][:4], expected)
            self.assertEqual({k: v for k, v in row.items() if k not in {"done", "expect"}},
                             {"at": 1999, "op": "finish", "round": 1, "ticket": 3, "ttl": 3000})


if __name__ == "__main__":
    unittest.main()
