"""Deterministic UI sharding, lane planning and timing-history helpers.

Pure Python standard library so the guards gate can exercise every rule without
a simulator, Xcode or Swift build.
"""

import json
import math
import os
import statistics
import tempfile
import time
from pathlib import Path

LANES_ENV = "MARINER_UI_LANES"
TIMINGS_ENV = "MARINER_UI_TIMINGS_FILE"
DEFAULT_TIMINGS_PATH = ".build/ui-timings.json"
DEFAULT_LOCAL_WIDTH = 2
DEFAULT_JOURNEY_SECONDS = 90.0
MAX_TIMING_SECONDS = 3600.0
MAX_HISTORY_SAMPLES = 5
HISTORY_SCHEMA = 1


def _is_number(value):
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    )


def _valid_seconds(value):
    return _is_number(value) and 0 < float(value) <= MAX_TIMING_SECONDS


def parse_lane_width(environment, journey_count):
    """Return the effective local lane width for the selected journeys.

    MARINER_UI_LANES is optional. The conservative default keeps two lanes,
    invalid values fail closed, and a width larger than the journey count is
    clamped so no lane is created without a journey.
    """
    if not isinstance(journey_count, int) or journey_count < 1:
        raise RuntimeError("UI lane planning requires at least one journey")
    raw = environment.get(LANES_ENV)
    if raw is None:
        requested = DEFAULT_LOCAL_WIDTH
    else:
        text = str(raw).strip()
        if not text or not text.isdigit():
            raise RuntimeError(
                f"Invalid {LANES_ENV}: expected a positive integer, got {raw!r}"
            )
        requested = int(text)
        if requested < 1:
            raise RuntimeError(
                f"Invalid {LANES_ENV}: expected a positive integer, got {raw!r}"
            )
    return min(requested, journey_count)


def resolve_timings_path(environment):
    raw = environment.get(TIMINGS_ENV)
    if raw is None:
        return DEFAULT_TIMINGS_PATH
    text = str(raw).strip()
    if text.lower() in ("", "off", "none", "disabled"):
        return None
    return text


def _extract_history_samples(entry):
    if _valid_seconds(entry):
        return [float(entry)]
    if not isinstance(entry, dict):
        return []
    candidates = entry.get("samples_seconds")
    if candidates is None:
        candidates = entry.get("samples")
    samples = []
    if isinstance(candidates, list):
        for value in candidates:
            if _valid_seconds(value):
                samples.append(float(value))
    if samples:
        return samples
    seconds = entry.get("seconds")
    if _valid_seconds(seconds):
        return [float(seconds)]
    return []


def _history_seconds(entry):
    samples = _extract_history_samples(entry)
    if not samples:
        return None
    return float(statistics.median(samples))


def load_timings(environment, known_journeys, default=DEFAULT_JOURNEY_SECONDS):
    """Load timing estimates with conservative defaults for every journey."""
    known = sorted(set(known_journeys))
    if not known:
        raise RuntimeError("Timing history requires at least one known journey")
    if not _valid_seconds(default):
        raise RuntimeError("Default journey timing must be a positive finite value")
    timings = {journey: float(default) for journey in known}
    path = resolve_timings_path(environment)
    info = {"path": path, "disabled": path is None, "notes": [], "loaded": 0}
    if path is None:
        return timings, info
    try:
        text = Path(path).read_text(encoding="utf-8")
    except FileNotFoundError:
        info["notes"].append(f"timing history not found at {path}; using defaults")
        return timings, info
    except OSError as error:
        info["notes"].append(f"timing history unreadable at {path}: {error}; using defaults")
        return timings, info
    try:
        payload = json.loads(text)
    except (TypeError, ValueError) as error:
        info["notes"].append(f"timing history invalid JSON at {path}: {error}; using defaults")
        return timings, info
    if not isinstance(payload, dict) or payload.get("schema") != HISTORY_SCHEMA:
        info["notes"].append(
            f"timing history schema mismatch at {path}; using defaults"
        )
        return timings, info
    entries = payload.get("journeys")
    if not isinstance(entries, dict):
        info["notes"].append(f"timing history missing journeys map at {path}; using defaults")
        return timings, info
    loaded = 0
    for journey in known:
        if journey not in entries:
            continue
        seconds = _history_seconds(entries[journey])
        if seconds is None:
            info["notes"].append(
                f"ignoring invalid timing history entry for {journey}"
            )
            continue
        timings[journey] = seconds
        loaded += 1
    info["loaded"] = loaded
    unknown = sorted(set(entries) - set(known))
    if unknown:
        info["notes"].append(f"ignoring unknown timing history journeys: {unknown}")
    return timings, info


def write_history(path, durations, known_journeys=None):
    """Merge successful journey durations into the history file atomically."""
    if path is None:
        return None
    known = set(known_journeys) if known_journeys is not None else None
    existing = {}
    try:
        payload = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, TypeError, ValueError):
        payload = None
    if isinstance(payload, dict) and payload.get("schema") == HISTORY_SCHEMA:
        entries = payload.get("journeys")
        if isinstance(entries, dict):
            for journey, entry in entries.items():
                samples = _extract_history_samples(entry)
                if samples:
                    existing[journey] = samples[-MAX_HISTORY_SAMPLES:]
    merged = dict(existing)
    for journey, seconds in durations.items():
        if not isinstance(journey, str) or not journey:
            continue
        if known is not None and journey not in known:
            continue
        if not _valid_seconds(seconds):
            continue
        samples = list(existing.get(journey, []))
        samples.append(float(seconds))
        samples = samples[-MAX_HISTORY_SAMPLES:]
        merged[journey] = samples
    if known is not None:
        merged = {journey: samples for journey, samples in merged.items() if journey in known}
    if not merged:
        return None
    output = {
        "schema": HISTORY_SCHEMA,
        "updated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "journeys": {},
    }
    for journey in sorted(merged):
        samples = [round(value, 3) for value in merged[journey]]
        output["journeys"][journey] = {
            "samples_seconds": samples,
            "seconds": round(float(statistics.median(samples)), 3),
        }
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    handle = tempfile.NamedTemporaryFile(
        "w",
        encoding="utf-8",
        dir=str(target.parent),
        prefix=target.name + ".",
        suffix=".tmp",
        delete=False,
    )
    temporary = handle.name
    try:
        with handle:
            json.dump(output, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, target)
    except Exception:
        try:
            os.unlink(temporary)
        except OSError:
            pass
        raise
    return output


def _duration(journey, timings, default):
    value = timings.get(journey)
    if _valid_seconds(value):
        return float(value)
    return float(default)


def _lpt_bins(journeys, count, timings, default):
    if not isinstance(count, int) or isinstance(count, bool) or count < 1:
        raise RuntimeError("Lane or partition count must be a positive integer")
    if not journeys:
        raise RuntimeError("Cannot plan UI journeys without journeys")
    if len(set(journeys)) != len(journeys):
        raise RuntimeError("Duplicate journeys in UI planning input")
    count = min(count, len(journeys))
    order = {journey: index for index, journey in enumerate(journeys)}
    ordered = sorted(
        journeys,
        key=lambda journey: (-_duration(journey, timings, default), journey),
    )
    bins = [[] for _ in range(count)]
    loads = [0.0] * count
    for journey in ordered:
        index = min(
            range(count),
            key=lambda candidate: (
                round(loads[candidate], 6),
                len(bins[candidate]),
                candidate,
            ),
        )
        bins[index].append(journey)
        loads[index] += _duration(journey, timings, default)
    for bucket in bins:
        bucket.sort(key=order.__getitem__)
        # A cold runner consumes part of the first case's watchdog budget.
        # Give that launch to the shortest case, keeping the rest in order.
        if count > 1:
            first = min(bucket, key=lambda j: _duration(j, timings, default))
            bucket.insert(0, bucket.pop(bucket.index(first)))
    return bins, loads


def plan_lanes(journeys, width, timings, default=DEFAULT_JOURNEY_SECONDS):
    """Assign journeys to local lanes with deterministic LPT balancing."""
    items = list(journeys)
    if not items:
        raise RuntimeError("Cannot plan UI lanes without journeys")
    if not isinstance(width, int) or isinstance(width, bool) or width < 1:
        raise RuntimeError("UI lane width must be a positive integer")
    if len(set(items)) != len(items):
        raise RuntimeError("Duplicate journeys in UI lane planning input")
    effective_width = min(width, len(items))
    bins, loads = _lpt_bins(items, effective_width, timings, default)
    if effective_width == 1:
        # Serial fallback keeps the exact requested order.
        bins = [items]
        loads = [sum(_duration(journey, timings, default) for journey in items)]
    lanes = [
        {
            "lane": index,
            "journeys": list(bucket),
            "estimated_seconds": round(float(loads[index]), 3),
        }
        for index, bucket in enumerate(bins)
    ]
    return {
        "requested_width": int(width),
        "width": effective_width,
        "lanes": lanes,
        "estimated_total_seconds": round(sum(loads), 3),
        "estimated_critical_path_seconds": round(max(loads), 3),
        "timings_seconds": {
            journey: round(_duration(journey, timings, default), 3)
            for journey in sorted(items)
        },
    }


def timing_model_snapshot(timings, journeys):
    """Return a JSON-safe timing map for every manifest journey."""
    return {
        journey: round(_duration(journey, timings, DEFAULT_JOURNEY_SECONDS), 3)
        for journey in sorted(journeys)
    }
