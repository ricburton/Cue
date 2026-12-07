#!/usr/bin/env python3
"""Back up explicit private sources sequentially, stopping at the disk reserve.

Never deletes a source, changes an existing plan, or publishes public media.
Restoring an initially online-only iCloud cache state is explicitly opt-in.
Use the existing backup Store state directory to share receipts and its lock.
"""
import argparse
import contextlib
import math
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from catalog import CatalogError, publisher_lock, read_json, stores_from_config
from incremental import load_credentials, run


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--selection", required=True)
    parser.add_argument("--base-plan", action="append", default=[],
                        help="Existing private plan/snapshot; repeat to merge several, verifying only their remote objects")
    parser.add_argument("--config", required=True)
    parser.add_argument("--env-file", required=True)
    parser.add_argument("--state", required=True, help="Separate resumable journal directory for this exact selection")
    parser.add_argument("--store-state", required=True, help="Shared existing backup receipts and publisher lock directory")
    parser.add_argument("--reserve-gib", type=float, default=20)
    parser.add_argument("--transient-margin-gib", type=float, default=0,
                        help="Additional free-space headroom before each new source; the reserve still applies throughout hydration")
    parser.add_argument("--pause-request-file",
                        help="Pause at a verified source boundary while this path exists; remove it explicitly to resume the same selection/state")
    parser.add_argument("--max-new-sources", type=int,
                        help="Verify at most this many new sources before pausing; already verified sources do not count, and a finished selection still completes its aggregate")
    parser.add_argument("--icloud-cache-helper", help="Optional separately validated binary restoring originally dataless iCloud sources to online-only after verified backup; disabled by default")
    args = parser.parse_args()
    if not 0 <= args.reserve_gib < 100_000:
        parser.error("reserve-gib must be finite and between 0 and 100000")
    if not math.isfinite(args.transient_margin_gib) or args.transient_margin_gib < 0:
        parser.error("transient-margin-gib must be finite and not negative")
    if args.max_new_sources is not None and args.max_new_sources <= 0:
        parser.error("max-new-sources must be a positive integer")
    margin_numerator, margin_denominator = args.transient_margin_gib.as_integer_ratio()
    transient_margin_bytes = margin_numerator * 1024**3 // margin_denominator
    try:
        config = read_json(args.config)
        spec = config["backup"]
        load_credentials(args.env_file, {spec["accessKeyEnv"], spec["secretKeyEnv"]})
        with contextlib.ExitStack() as locks:
            # Both locks are nonblocking. No work/hydration starts while another
            # runner owns either the shared Store state or this run's journal.
            for path in sorted({Path(args.state).resolve(), Path(args.store_state).resolve()}):
                locks.enter_context(publisher_lock(path))
            backup, = stores_from_config(config, args.store_state, roles=("backup",))
            result = run(args.selection, backup, args.state, int(args.reserve_gib * 1024**3),
                         [read_json(path) for path in args.base_plan],
                         icloud_cache_helper=Path(args.icloud_cache_helper).resolve(strict=True) if args.icloud_cache_helper else None,
                         pause_request_path=args.pause_request_file,
                         transient_margin_bytes=transient_margin_bytes,
                         max_new_sources=args.max_new_sources)
        print("Private incremental backup:", result["status"],
              str(result["verifiedSources"]) + "/" + str(result["selectedSources"]), "sources verified")
        if result["status"] == "needs-space":
            parser.exit(2, "Disk reserve reached; sources are preserved. Free space safely and resume the same selection/state.\n")
        if result["status"] == "paused":
            instruction = ("remove the pause request explicitly before resuming" if result.get("pauseReason") == "request-file"
                           else "resume when ready")
            parser.exit(3, "Private backup paused at a verified source boundary; " + instruction + " with the same selection/state.\n")
    except Exception as error:
        # Do not expose credential values or provider request details.
        reason = str(error) if isinstance(error, CatalogError) else type(error).__name__
        parser.exit(1, "Private incremental backup stopped: " + reason + "\n")


if __name__ == "__main__":
    main()
