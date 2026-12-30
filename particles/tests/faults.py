"""Mutate a private shader copy and require a specific runtime diagnostic."""

import argparse
from dataclasses import dataclass
from pathlib import Path
import shutil
import subprocess
import tempfile


@dataclass(frozen=True)
class Mutation:
    name: str
    shader: str
    before: str
    after: str
    diagnostic: str


CASES = (
    Mutation(
        "tail", "Transform.metal",
        "if (i < count) out[i] = input[i]",
        "if (i <= count) out[i] = input[i]",
        "2D transform or tail sentinel failed",
    ),
    Mutation(
        "seed-index", "Particles.metal",
        "out[i] = evaluate(origins[i], f);",
        "out[i] = evaluate(origins[0], f);",
        "CPU/GPU state disagreement",
    ),
    Mutation(
        "residual", "Particles.metal",
        "float a = v.color.a *",
        "float a = max(0.1f, v.color.a) *",
        "residual after deletion",
    ),
    Mutation(
        "replacement", "Particles.metal",
        "out[i] = s;",
        "if (source.get_width() == 1) s.tint.x = 0;\n    out[i] = s;",
        "50K stress: noncontributing, offscreen or stale instance",
    ),
    Mutation(
        "fused-mask", "Particles.metal",
        "mask[i] = visibleMask(state, f.viewport);",
        "mask[i] = i == 0 ? 0u : visibleMask(state, f.viewport);",
        "opaque stress count mismatch",
    ),
    Mutation(
        "double-premultiply", "Particles.metal",
        "float4(v.color.rgb * a, a)",
        "float4(v.color.rgb * a * a, a)",
        "source-over colour or order mismatch",
    ),
    Mutation(
        "viewport", "Particles.metal",
        "all(s.pixel + s.radius > 0.f)",
        "all(s.pixel > 0.f)",
        "partial coverage misclassified",
    ),
    Mutation(
        "faint-alpha", "Particles.metal",
        "s.opacity > 0.f && intersects",
        "s.opacity > 0.001f && intersects",
        "partial coverage misclassified",
    ),
    Mutation(
        "indirect-count", "Selection.metal",
        "uint4(4, prefix, 0, 0)",
        "uint4(4, prefix / 2, 0, 0)",
        "wrong selection count",
    ),
    Mutation(
        "selection-order", "Selection.metal",
        "indices[destination] = i;",
        "indices[destination] = count - 1 - i;",
        "unstable selection order",
    ),
    Mutation(
        "empty-reuse", "Selection.metal",
        "if (lane == 255) arguments[0]",
        "if (lane == 255 && groups > 0) arguments[0]",
        "wrong selection count",
    ),
)


def execute(case, root, build):
    shader = root / "shaders" / case.shader
    source = shader.read_text()
    if source.count(case.before) != 1:
        raise RuntimeError(f"{case.name}: expected exactly one mutation target")
    shader.write_text(source.replace(case.before, case.after))
    if case.shader == "Transform.metal":
        args = [build / "dispatch-test", shader]
    elif case.shader == "Selection.metal":
        args = [build / "selection-test", shader]
    else:
        target = "snapshot-test" if case.name == "double-premultiply" else "particle-test"
        args = [build / target, root]
    result = subprocess.run(args, capture_output=True, text=True, timeout=45)
    if result.returncode != 1 or case.diagnostic not in result.stderr.splitlines():
        raise RuntimeError(
            f"{case.name}: expected {case.diagnostic!r}, "
            f"exit {result.returncode}, stderr {result.stderr!r}"
        )
    print(f"{case.name} detected | {case.diagnostic}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    args = parser.parse_args()
    project = Path(__file__).resolve().parents[1]
    for case in CASES:
        with tempfile.TemporaryDirectory(prefix="particle-mutation-") as temp:
            root = Path(temp)
            shutil.copytree(project / "shaders", root / "shaders")
            (root / "include").mkdir()
            shutil.copyfile(project / "include/Motion.h", root / "include/Motion.h")
            execute(case, root, args.build.resolve())


if __name__ == "__main__":
    main()
