#!/usr/bin/env python3
"""Run the real Swift/Rust clients against the real Go group HTTP handler.

The fixture is loopback-only, has fake members, and does not access the deployment database or audio.
Prepare the MLS XCFramework first with scripts/prepare-mls.sh.
Set CHIRP_GROUP_MEASURE to an output JSON path to run only the four-second
steady-state traffic measurement. CHIRP_GROUP_RECOVERY_METRICS optionally records
the loopback event/restart/revocation timings from the ordinary fault scenario.
CHIRP_GROUP_STARTUP_METRICS records ten solo and trusted-pair group startup samples.
"""
import argparse
import os
from pathlib import Path
import tempfile

from protocol_fixtures import build_go, go_fixture, swift_test

# These scenarios change shared fixture state. Run each in a separate process.
TESTS = (
    "changedServerDuringMediaConnectRequiresFreshGroupConfiguration",
    "groupPauseErasesBothRoundsWhileMediaIsBlocked",
    "groupResumesOnlyAfterEveryReadyAndFirstLease",
    "groupWithoutLocalIdentityApprovalNeverInstallsContentKeys",
    "groupWaitsForHumanVerificationThenEstablishesFreshMutualKeys",
    "groupMutualContextNeedsNoOwnerInvitationAndStillRekeys",
    "groupTerminalFailureCannotBeClearedByALateRestartConfiguration",
    "groupLocalTrustWithdrawalOverridesActiveLease",
    "groupLoginExpiryRetiresMediaWhileServerSnapshotIsStalled",
    "groupEventRecoveryIntegration",
    "groupCoordinatorIntegration",
    "callLifecycleRealGroupIntegration",
    "trustedRoomMicrophoneIntentIntegration",
    "groupSmoothRotationKeepsPermissionWhilePreparingAndAcrossRepeatedCutovers",
    "groupSmoothRotationRevocationRejectsLatePreparedInstall",
    "groupSmoothRotationRenewsPermissionAfterDelayedActivation",
    "groupCompletedRotationSurvivesALateNextLease",
    "groupLeaseExpiryPausesAndRecoversWithFreshKeys",
    "groupRejectsUnknownProtocol",
    "groupSmoothRotationUnexpectedMediaRejectionFailsClosed",
)
METRICS = ("CHIRP_GROUP_MEASURE", "CHIRP_GROUP_RECOVERY_METRICS",
           "CHIRP_GROUP_STARTUP_METRICS", "CHIRP_GROUP_STARTUP_RTT_MS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--key-age", action="store_true", help="verify client-forced rekey before a 30-minute server rotation")
    mode.add_argument("--candidate-timeout", action="store_true", help="block rotation preparation and verify old keys expire")
    args = parser.parse_args()

    server = {}
    client = {key: os.environ[key] for key in METRICS if os.environ.get(key)}
    if sum((args.key_age, args.candidate_timeout, "CHIRP_GROUP_MEASURE" in client,
            "CHIRP_GROUP_STARTUP_METRICS" in client)) > 1:
        parser.error("choose only one of key age, candidate timeout, traffic measurement or startup timings")
    if args.key_age:
        server.update(CHIRP_GROUP_TEST_ROTATION="30m", CHIRP_GROUP_TEST_TRANSITION="12s")
        client["CHIRP_GROUP_TEST_FORCE_REKEY"] = "1"
        tests = ("groupForcesFreshSecretsBeforeLongServerRotationInterval",)
    elif args.candidate_timeout:
        server.update(CHIRP_GROUP_TEST_ROTATION="40s", CHIRP_GROUP_TEST_TRANSITION="30s")
        client["CHIRP_GROUP_TEST_CANDIDATE"] = "1"
        tests = ("groupCandidateTimeoutRetiresMediaBeforeBlockedPreparationReturns",)
    elif "CHIRP_GROUP_MEASURE" in client:
        tests = ("groupSteadyStateTraffic",)
    elif "CHIRP_GROUP_STARTUP_METRICS" in client:
        tests = ("groupStartupTimings",)
    else:
        tests = TESTS

    with tempfile.TemporaryDirectory(prefix="chirp-group-") as directory:
        work = Path(directory)
        binary = build_go(work, "./internal/group/testdata/server")
        with go_fixture(binary, work, **server) as fixture:
            client["CHIRP_GROUP_TEST_URL"] = fixture["url"]
            for test in tests:
                swift_test(test, client)


if __name__ == "__main__":
    main()
