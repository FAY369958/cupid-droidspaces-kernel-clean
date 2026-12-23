#!/usr/bin/env python3
"""Audit the pinned build's first-stage/vendor_dlkm split without modifying outputs."""
from collections import defaultdict, Counter
from pathlib import Path
import sys

dist = Path(sys.argv[1])
report = Path(sys.argv[2])
lines = ["Module stage split audit (read-only)."]
if not dist.is_dir():
    lines += ["DIST_STATUS=NOT_FOUND", "SPLIT_STATUS=NOT_RUN"]
else:
    modules = sorted(p for p in dist.rglob("*.ko") if p.is_file())
    by_name = defaultdict(list)
    for module in modules:
        by_name[module.name].append(module.relative_to(dist).as_posix())
    lines.append(f"DIST_KO_COUNT={len(modules)}")
    lines.append(f"DIST_UNIQUE_BASENAMES={len(by_name)}")
    ambiguous = sorted(name for name, paths in by_name.items() if len(paths) > 1)
    lines.append(f"DIST_DUPLICATE_BASENAME_COUNT={len(ambiguous)}")
    if ambiguous:
        lines.append("DIST_DUPLICATE_BASENAMES=" + ",".join(ambiguous))

    first_file = dist / "modules.load"
    vendor_file = dist / "vendor_dlkm.modules.load"

    def read_names(path):
        return [Path(line.strip()).name for line in path.read_text().splitlines()
                if line.strip() and not line.lstrip().startswith("#")]

    if not first_file.is_file():
        lines += [
            "FIRST_STAGE_LIST=NOT_FOUND",
            "UPSTREAM_FALLBACK=ALL_DIST_MODULES_FIRST_STAGE",
            "SPLIT_STATUS=WARN_FIRST_STAGE_FALLBACK",
        ]
    else:
        first = read_names(first_file)
        first_set = set(first)
        lines.append(f"FIRST_STAGE_LIST_COUNT={len(first)}")
        lines.append(f"FIRST_STAGE_LIST_DUPLICATE_COUNT={sum(n - 1 for n in Counter(first).values() if n > 1)}")
        missing_first = sorted(first_set - set(by_name))
        ambiguous_first = sorted(name for name in first_set if len(by_name.get(name, [])) > 1)
        lines.append(f"FIRST_STAGE_MISSING_COUNT={len(missing_first)}")
        if missing_first:
            lines.append("FIRST_STAGE_MISSING=" + ",".join(missing_first))
        lines.append(f"FIRST_STAGE_AMBIGUOUS_BASENAME_COUNT={len(ambiguous_first)}")

        if vendor_file.is_file():
            vendor = read_names(vendor_file)
            vendor_set = set(vendor)
            lines.append(f"VENDOR_DLKM_LIST_COUNT={len(vendor)}")
            lines.append(f"VENDOR_DLKM_LIST_DUPLICATE_COUNT={sum(n - 1 for n in Counter(vendor).values() if n > 1)}")
            missing_vendor = sorted(vendor_set - set(by_name))
            overlap = sorted(first_set & vendor_set)
            unclassified = sorted(set(by_name) - first_set - vendor_set)
            ambiguous_vendor = sorted(name for name in vendor_set if len(by_name.get(name, [])) > 1)
            lines.append(f"VENDOR_DLKM_MISSING_COUNT={len(missing_vendor)}")
            lines.append(f"STAGE_LIST_OVERLAP_COUNT={len(overlap)}")
            lines.append(f"DIST_UNCLASSIFIED_COUNT={len(unclassified)}")
            lines.append(f"VENDOR_DLKM_AMBIGUOUS_BASENAME_COUNT={len(ambiguous_vendor)}")
            if missing_vendor:
                lines.append("VENDOR_DLKM_MISSING=" + ",".join(missing_vendor))
            if overlap:
                lines.append("STAGE_LIST_OVERLAP=" + ",".join(overlap))
            if unclassified:
                lines.append("DIST_UNCLASSIFIED=" + ",".join(unclassified))
            failures = (missing_first or missing_vendor or overlap or unclassified or
                        ambiguous or ambiguous_first or ambiguous_vendor)
            lines.append("SPLIT_STATUS=" + ("FAIL_REVIEW_REQUIRED" if failures else "PASS_LISTS_COVER_DIST"))
        else:
            lines += ["VENDOR_DLKM_LIST=NOT_FOUND", "SPLIT_STATUS=WARN_VENDOR_LIST_MISSING"]

report.parent.mkdir(parents=True, exist_ok=True)
report.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
