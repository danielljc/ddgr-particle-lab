"""Validate a complete particle replay before summarizing timed and visual evidence."""

import argparse
import csv
import hashlib
import json
import math
import sys
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path

COUNTS = (2000, 10000, 50000)
PATHS = ("CPU", "compute", "vertex", "compact")
CYCLES = 4
STEPS = 40
FRAME_COUNT = STEPS * CYCLES
REFERENCE_STEPS = 48
TIMING_COLUMNS = ("cpu_submit_ms", "gpu_command_ms", "serial_elapsed_ms")
SAMPLE_FIELDS = ("count", "path", "frame", "progress", *TIMING_COLUMNS, "order")
VISIBILITY_FIELDS = ("frame", "progress", "submitted", "selected", "changed_pixels")
BACKGROUND = bytes((12, 18, 32))
WIDTH = 512
HEIGHT = 320
PPM_HEADER = f"P6\n{WIDTH} {HEIGHT}\n255\n".encode("ascii")


@dataclass(frozen=True)
class Sample:
    progress: float
    cpu_submit_ms: float
    gpu_command_ms: float
    serial_elapsed_ms: float


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_table(path, fields):
    with path.open(encoding="utf-8", newline="") as stream:
        reader = csv.DictReader(stream, strict=True)
        require(reader.fieldnames == list(fields), f"{path.name}: unexpected columns")
        for row in reader:
            location = f"{path.name}:{reader.line_num}"
            require(None not in row and None not in row.values(), f"{location}: wrong field count")
            yield location, row


def number(raw, location, name):
    value = float(raw)
    require(math.isfinite(value) and value >= 0, f"{location}: invalid {name}")
    return value


def check_progress(row, expected, location):
    progress = number(row["progress"], location, "progress")
    require(0 <= progress <= 1 and abs(progress - expected) < 1e-6,
            f"{location}: mismatched animation clock")
    return progress


def read_samples(path):
    samples = defaultdict(dict)
    for location, row in read_table(path, SAMPLE_FIELDS):
        count = int(row["count"])
        variant = row["path"]
        frame = int(row["frame"])
        require(count in COUNTS and variant in PATHS, f"{location}: unknown benchmark group")
        require(0 <= frame < FRAME_COUNT, f"{location}: frame outside cycle")
        group = samples[count, variant]
        require(frame not in group, f"{location}: duplicate frame")
        cycle, step = divmod(frame, STEPS)
        progress = check_progress(row, step / (STEPS - 1), location)
        order = (PATHS.index(variant) - step - cycle) % len(PATHS)
        require(int(row["order"]) == order, f"{location}: invalid variant rotation")
        times = [number(row[key], location, key) for key in TIMING_COLUMNS]
        require(times[0] <= times[2], f"{location}: submit exceeds elapsed time")
        require(times[2] > 0, f"{location}: missing elapsed time")
        group[frame] = Sample(progress, *times)
    for count in COUNTS:
        for variant in PATHS:
            group = samples[count, variant]
            require(len(group) == FRAME_COUNT, f"{count}/{variant}: incomplete cycle")
            require(any(s.gpu_command_ms > 0 for s in group.values()),
                    f"{count}/{variant}: GPU timestamps unavailable")
    return dict(samples)


def read_visibility(path):
    selected = {}
    for location, row in read_table(path, VISIBILITY_FIELDS):
        frame = int(row["frame"])
        require(0 <= frame <= REFERENCE_STEPS, f"{location}: unknown reference frame")
        require(frame not in selected, f"{location}: duplicate reference")
        check_progress(row, frame / REFERENCE_STEPS, location)
        submitted = int(row["submitted"])
        active = int(row["selected"])
        require(submitted == COUNTS[-1], f"{location}: unexpected capacity")
        require(0 <= active <= submitted, f"{location}: invalid indirect count")
        require(int(row["changed_pixels"]) == 0, f"{location}: direct/indirect image mismatch")
        selected[frame] = active
    require(len(selected) == REFERENCE_STEPS + 1, "incomplete visibility trace")
    require(selected[0] == selected[REFERENCE_STEPS] == 0, "residual endpoints")
    require(max(selected.values()) > 0, "visibility trace has no live particles")
    return selected


def verify_images(directory, reference=None):
    names = [f"{frame:02d}.ppm" for frame in range(REFERENCE_STEPS + 1)]
    files = sorted(path.name for path in directory.glob("*.ppm"))
    require(names == files, "missing or unexpected PPM frames")
    hashes = {}
    blank = BACKGROUND * (WIDTH * HEIGHT)
    for name in names:
        data = (directory / name).read_bytes()
        require(data.startswith(PPM_HEADER), f"{name}: wrong image header")
        pixels = data[len(PPM_HEADER):]
        require(len(pixels) == len(blank), f"{name}: truncated or oversized image")
        if name == names[0]:
            require(pixels != blank, "missing initial snapshot")
        if name == names[-1]:
            require(pixels == blank, "terminal image not clear")
        hashes[name] = hashlib.sha256(data).hexdigest()
    require(len(set(hashes.values())) > 2, "no intermediate animation")
    if reference is not None:
        expected = json.loads(reference.read_text(encoding="utf-8"))
        require(isinstance(expected, dict) and set(expected) == set(names),
                "reference manifest has unexpected keys")
        for name in names:
            require(hashes[name] == expected[name], f"{name}: reference digest mismatch")
    return hashes


def read_device(path):
    fields = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        key, sep, value = line.partition("=")
        require(sep and key and value and key not in fields, "invalid device metadata")
        fields[key] = value
    for key in ("device", "os", "selection_bytes_per_slot", "sprite_bytes_per_slot"):
        require(key in fields, f"missing {key}")
    expected = {
        "viewport": f"{WIDTH}x{HEIGHT}",
        "snapshot": "160x160",
        "cycles": str(CYCLES),
        "frames_per_cycle": str(STEPS),
        "warmup_per_variant": "16",
    }
    for key, value in expected.items():
        require(fields.get(key) == value, f"unexpected {key}")
    for key in ("selection_bytes_per_slot", "sprite_bytes_per_slot"):
        require(int(fields[key]) > 0, f"invalid {key}")
    return fields


def percentile(values, quantile):
    require(values and 0 < quantile <= 1, "empty distribution or invalid percentile")
    ordered = sorted(values)
    return ordered[math.ceil(len(ordered) * quantile) - 1]


def distribution(values):
    return {
        "p50": percentile(values, .50),
        "p95": percentile(values, .95),
        "p99": percentile(values, .99),
    }


def summarize_groups(samples):
    groups = []
    for count in COUNTS:
        for variant in PATHS:
            rows = samples[count, variant]
            result = {"count": count, "path": variant, "frames": len(rows)}
            for column in TIMING_COLUMNS:
                result[column] = distribution([getattr(sample, column) for sample in rows.values()])
            groups.append(result)
    return groups


def compare_paths(samples, count, lower, upper):
    # Pair draws by the exact cycle and progress, never by file order or rank.
    direct = samples[count, "compute"]
    compact = samples[count, "compact"]
    frames = [i for i in sorted(direct) if lower <= direct[i].progress < upper]
    require(frames, "empty phase")
    differences = [
        compact[i].gpu_command_ms - direct[i].gpu_command_ms
        for i in frames
    ]
    return {
        "paired_frames": len(frames),
        "direct_gpu_ms": distribution([direct[i].gpu_command_ms for i in frames]),
        "compact_gpu_ms": distribution([compact[i].gpu_command_ms for i in frames]),
        "compact_minus_direct_gpu_ms": distribution(differences),
        "compact_faster_frames": sum(delta < 0 for delta in differences),
    }


def summarize_phases(samples):
    # Fixed progress windows avoid selecting the most favourable samples after the run.
    phases = (("early", 0, .2), ("middle", .2, .8), ("late", .8, 1.01))
    result = {}
    for count in COUNTS:
        result[str(count)] = {
            name: compare_paths(samples, count, low, high)
            for name, low, high in phases
        }
    return result


def summarize_visibility(selected):
    before = len(selected) * COUNTS[-1]
    after = sum(selected.values())
    return {
        "reference_frames": len(selected),
        "direct_instances": before,
        "indirect_instances": after,
        "skipped_fraction": (before - after) / before,
        "peak_selected": max(selected.values()),
        "zero_draw_frames": sum(n == 0 for n in selected.values()),
    }


def analyze(directory, reference=None):
    metadata = read_device(directory / "device.txt")
    samples = read_samples(directory / "samples.csv")
    selected = read_visibility(directory / "visibility.csv")
    hashes = verify_images(directory / "frames", reference)
    return {
        "metadata": metadata,
        "groups": summarize_groups(samples),
        "phases": summarize_phases(samples),
        "dense_window": compare_paths(samples, COUNTS[-1], .45, .55),
        "visibility": summarize_visibility(selected),
        "sha256": hashes,
    }


def render_text(report):
    metadata = report["metadata"]
    visibility = report["visibility"]
    lines = [
        f"{metadata['device']} · {metadata['viewport']} 离屏绘制 · 单位 ms",
        "",
        "| 输入数 | 路径 | CPU 提交 P50 | GPU 命令 P50 | 串行耗时 P50 / P95 / P99 |",
        "|---:|---|---:|---:|---:|",
    ]
    for group in report["groups"]:
        cpu = group["cpu_submit_ms"]["p50"]
        gpu = group["gpu_command_ms"]["p50"]
        elapsed = group["serial_elapsed_ms"]
        quantiles = " / ".join(f"{elapsed[key]:.4f}" for key in ("p50", "p95", "p99"))
        lines.append(
            f"| {group['count']:,} | {group['path']} | {cpu:.4f} | {gpu:.4f} | {quantiles} |"
        )
    lines.extend([
        "",
        f"49 帧合计绘制实例从 {visibility['direct_instances']:,} 变为 "
        f"{visibility['indirect_instances']:,}，减少 {visibility['skipped_fraction']:.2%}。",
        "",
        "| 50,000 档进度 | 配对帧数 | 直接绘制 GPU P50 | 压缩绘制 GPU P50 | 配对差值 P50 |",
        "|---|---:|---:|---:|---:|",
    ])
    for name, phase in report["phases"]["50000"].items():
        direct = phase["direct_gpu_ms"]["p50"]
        compact = phase["compact_gpu_ms"]["p50"]
        delta = phase["compact_minus_direct_gpu_ms"]["p50"]
        lines.append(
            f"| {name} | {phase['paired_frames']} | {direct:.4f} | {compact:.4f} | {delta:+.4f} |"
        )
    dense = report["dense_window"]
    delta = dense["compact_minus_direct_gpu_ms"]["p50"]
    lines.extend([
        "",
        f"另取进度 45% 至 55% 的密集窗口，共 {dense['paired_frames']} 对，"
        f"GPU 耗时配对差值 P50 为 {delta:+.4f} ms。",
    ])
    lines.append("差值按相同帧的压缩路径减直接路径计算。负值表示该帧压缩路径耗时较低。")
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--reference", type=Path, help="optional name-to-SHA256 JSON manifest")
    parser.add_argument("--json", action="store_true", help="emit machine-readable evidence")
    args = parser.parse_args()
    try:
        report = analyze(args.directory, args.reference)
        if args.json:
            print(json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False))
        else:
            print(render_text(report))
    except (ValueError, OSError, csv.Error) as error:
        print(f"Invalid replay: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
