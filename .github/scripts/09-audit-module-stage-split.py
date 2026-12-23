#!/usr/bin/env python3
"""Read-only audit of the pinned build's module split and copied outputs."""
from collections import Counter, defaultdict
from pathlib import Path
import sys

dist = Path(sys.argv[1])
report = Path(sys.argv[2])
device_out = Path(sys.argv[3]) if len(sys.argv) > 3 else None
source_list = Path(sys.argv[4]) if len(sys.argv) > 4 else None
lines = ["Module stage split audit (read-only)."]

def read_names(path):
    return [Path(line.strip()).name for line in path.read_text().splitlines()
            if line.strip() and not line.lstrip().startswith("#")]

def module_files(root, recursive=False):
    if not root.is_dir():
        return []
    paths = root.rglob("*.ko") if recursive else root.glob("*.ko")
    return sorted(p for p in paths if p.is_file())

if not dist.is_dir():
    lines += ["DIST_STATUS=NOT_FOUND", "SPLIT_STATUS=NOT_RUN"]
else:
    modules = module_files(dist, True)
    by_name = defaultdict(list)
    for module in modules:
        by_name[module.name].append(module.relative_to(dist).as_posix())
    dist_names = set(by_name)
    ambiguous = sorted(n for n, paths in by_name.items() if len(paths) > 1)
    lines += [f"DIST_KO_COUNT={len(modules)}", f"DIST_UNIQUE_BASENAMES={len(dist_names)}",
              f"DIST_DUPLICATE_BASENAME_COUNT={len(ambiguous)}"]
    if ambiguous:
        lines.append("DIST_DUPLICATE_BASENAMES=" + ",".join(ambiguous))

    first_file, vendor_file = dist / "modules.load", dist / "vendor_dlkm.modules.load"
    first_missing, first_ambiguous = [], []
    vendor_missing, overlap, unclassified, vendor_mismatch = [], [], [], []
    if not first_file.is_file():
        # Pinned prepare_vendor.sh fallback: all dist modules become first-stage.
        expected_first = dist_names
        lines += ["FIRST_STAGE_LIST=NOT_FOUND", "UPSTREAM_FALLBACK=ALL_DIST_MODULES_FIRST_STAGE"]
    else:
        first = read_names(first_file)
        expected_first = set(first)
        first_missing = sorted(expected_first - dist_names)
        first_ambiguous = sorted(n for n in expected_first if len(by_name.get(n, [])) > 1)
        lines += [f"FIRST_STAGE_LIST_COUNT={len(first)}",
                  f"FIRST_STAGE_LIST_DUPLICATE_COUNT={sum(n - 1 for n in Counter(first).values() if n > 1)}",
                  f"FIRST_STAGE_MISSING_COUNT={len(first_missing)}",
                  f"FIRST_STAGE_AMBIGUOUS_BASENAME_COUNT={len(first_ambiguous)}"]
        if first_missing:
            lines.append("FIRST_STAGE_MISSING=" + ",".join(first_missing))

    # Compare generated first-stage modules with the pinned Cupid source policy.
    # Source-list entries absent from dist may be trimmed or built-in.
    if source_list is not None and source_list.is_file():
        source_policy = set(read_names(source_list))
        source_expected_first = source_policy & dist_names
        source_policy_mismatch = sorted(source_expected_first ^ expected_first)
        lines += [
            "SOURCE_MODULE_POLICY=FOUND",
            f"SOURCE_POLICY_EXPECTED_FIRST_STAGE_COUNT={len(source_expected_first)}",
            f"SOURCE_POLICY_FIRST_STAGE_MISMATCH_COUNT={len(source_policy_mismatch)}",
        ]
        if source_policy_mismatch:
            lines.append("SOURCE_POLICY_FIRST_STAGE_MISMATCH=" + ",".join(source_policy_mismatch))
    else:
        source_policy_mismatch = []
        lines.append("SOURCE_MODULE_POLICY=NOT_FOUND_NOT_VALIDATED")

    expected_vendor = dist_names - expected_first
    if vendor_file.is_file():
        vendor = read_names(vendor_file)
        vendor_set = set(vendor)
        vendor_missing = sorted(vendor_set - dist_names)
        overlap = sorted(expected_first & vendor_set)
        unclassified = sorted(dist_names - expected_first - vendor_set)
        vendor_mismatch = sorted(expected_vendor ^ vendor_set)
        lines += [f"VENDOR_DLKM_LIST_COUNT={len(vendor)}",
                  f"VENDOR_DLKM_LIST_DUPLICATE_COUNT={sum(n - 1 for n in Counter(vendor).values() if n > 1)}",
                  f"VENDOR_DLKM_MISSING_COUNT={len(vendor_missing)}",
                  f"STAGE_LIST_OVERLAP_COUNT={len(overlap)}",
                  f"DIST_UNCLASSIFIED_COUNT={len(unclassified)}",
                  f"VENDOR_LIST_COMPLEMENT_MISMATCH_COUNT={len(vendor_mismatch)}"]
        for label, values in (("VENDOR_DLKM_MISSING", vendor_missing), ("STAGE_LIST_OVERLAP", overlap),
                              ("DIST_UNCLASSIFIED", unclassified),
                              ("VENDOR_LIST_COMPLEMENT_MISMATCH", vendor_mismatch)):
            if values:
                lines.append(label + "=" + ",".join(values))
    else:
        vendor_mismatch = sorted(expected_vendor)
        lines += ["VENDOR_DLKM_LIST=NOT_FOUND",
                  f"VENDOR_LIST_COMPLEMENT_MISMATCH_COUNT={len(vendor_mismatch)}"]

    split_fail = bool(first_missing or first_ambiguous or ambiguous or vendor_missing or overlap
                      or unclassified or vendor_mismatch or source_policy_mismatch)
    lines.append("SPLIT_STATUS=" + ("FAIL_REVIEW_REQUIRED" if split_fail else "PASS_LISTS_COVER_DIST"))

    # prepare_vendor.sh copies first-stage modules to device_out/*.ko and the
    # complement of that set to device_out/vendor_dlkm/*.ko.
    if device_out is None:
        lines.append("COPIED_OUTPUT_AUDIT=NOT_RUN_NO_DEVICE_OUTPUT_ARGUMENT")
    else:
        first_actual = {p.name for p in module_files(device_out)}
        vendor_actual = {p.name for p in module_files(device_out / "vendor_dlkm")}
        first_missing_copy = sorted(expected_first - first_actual)
        first_extra_copy = sorted(first_actual - expected_first)
        vendor_missing_copy = sorted(expected_vendor - vendor_actual)
        vendor_extra_copy = sorted(vendor_actual - expected_vendor)
        lines += ["COPIED_OUTPUT_AUDIT=RUN",
                  f"DEVICE_FIRST_STAGE_ACTUAL_COUNT={len(first_actual)}",
                  f"DEVICE_FIRST_STAGE_MISSING_COUNT={len(first_missing_copy)}",
                  f"DEVICE_FIRST_STAGE_EXTRA_COUNT={len(first_extra_copy)}",
                  f"DEVICE_VENDOR_DLKM_ACTUAL_COUNT={len(vendor_actual)}",
                  f"DEVICE_VENDOR_DLKM_MISSING_COUNT={len(vendor_missing_copy)}",
                  f"DEVICE_VENDOR_DLKM_EXTRA_COUNT={len(vendor_extra_copy)}"]
        for label, values in (("DEVICE_FIRST_STAGE_MISSING", first_missing_copy),
                              ("DEVICE_FIRST_STAGE_EXTRA", first_extra_copy),
                              ("DEVICE_VENDOR_DLKM_MISSING", vendor_missing_copy),
                              ("DEVICE_VENDOR_DLKM_EXTRA", vendor_extra_copy)):
            if values:
                lines.append(label + "=" + ",".join(values))
        copy_fail = bool(first_missing_copy or first_extra_copy or vendor_missing_copy or vendor_extra_copy)
        if copy_fail:
            lines.append("COPIED_OUTPUT_STATUS=FAIL_REVIEW_REQUIRED")
        else:
            lines.append("COPIED_OUTPUT_STATUS=PASS_COPIED_FILES_MATCH")

report.parent.mkdir(parents=True, exist_ok=True)
report.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
