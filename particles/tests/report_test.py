"""Regression tests for malformed, incomplete or mispaired replay evidence."""

import csv
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import summarize as report


def sample_rows():
    for count in report.COUNTS:
        for frame in range(report.FRAME_COUNT):
            cycle, step = divmod(frame, report.STEPS)
            for variant, path in enumerate(report.PATHS):
                order = (variant - step - cycle) % 4
                yield [
                    count, path, frame, step / (report.STEPS - 1),
                    .02, .04 + variant * .01, .25, order,
                ]


def visibility_rows():
    for i in range(49):
        yield [i, i / 48, 50000, 50000 if i == 24 else 0, 0]


class TableCase(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)

    def table(self, columns, rows):
        path = self.root / "test.csv"
        with path.open("w", newline="") as stream:
            writer = csv.writer(stream)
            writer.writerow(columns)
            writer.writerows(rows)
        return path


class TimingTest(TableCase):
    def samples(self, rows):
        return report.read_samples(self.table(report.SAMPLE_FIELDS, rows))

    def test_unordered_input(self):
        groups = self.samples(reversed(list(sample_rows())))
        phases = report.summarize_phases(groups)
        self.assertEqual(len(report.summarize_groups(groups)), 12)
        for count in report.COUNTS:
            rows = phases[str(count)]
            self.assertEqual(rows["early"]["paired_frames"], 32)
            self.assertEqual(rows["middle"]["paired_frames"], 96)
            self.assertEqual(rows["late"]["paired_frames"], 32)
            self.assertEqual(rows["early"]["compact_faster_frames"], 0)

    def test_frame_pairing_before_ranking(self):
        def sample(gpu):
            return report.Sample(.5, .1, gpu, 100)

        groups = {
            (1, "compute"): {1: sample(1), 2: sample(5), 3: sample(9)},
            (1, "compact"): {3: sample(2), 2: sample(7), 1: sample(4)},
        }
        summary = report.compare_paths(groups, 1, 0, 1)
        self.assertEqual(summary["compact_minus_direct_gpu_ms"]["p50"], 2)
        self.assertEqual(summary["compact_faster_frames"], 1)

    def test_percentiles(self):
        values = list(reversed(range(1, 101)))
        self.assertEqual(report.distribution(values), {"p50": 50, "p95": 95, "p99": 99})
        self.assertEqual(report.percentile([3, 1], .5), 1)
        with self.assertRaises(ValueError):
            report.percentile([], .95)

    def test_duplicate_frame(self):
        rows = list(sample_rows())
        rows[-1] = rows[0]
        with self.assertRaisesRegex(ValueError, "duplicate frame"):
            self.samples(rows)

    def test_missing_frame(self):
        with self.assertRaisesRegex(ValueError, "incomplete cycle"):
            self.samples(list(sample_rows())[:-1])

    def test_bad_rotation_or_clock(self):
        for index, value, reason in [
            (0, 0, "unknown benchmark"),
            (1, "other", "unknown benchmark"),
            (2, -1, "outside cycle"),
            (3, .4, "clock"),
            (7, 3, "rotation"),
        ]:
            with self.subTest(index=index):
                row = next(sample_rows())
                row[index] = value
                with self.assertRaisesRegex(ValueError, reason):
                    self.samples([row])

    def test_bad_time(self):
        for column in range(4, 7):
            for value in ("nan", "inf", "-inf", -.001, ""):
                with self.subTest(column=column, value=value):
                    row = next(sample_rows())
                    row[column] = value
                    with self.assertRaises(ValueError):
                        self.samples([row])

    def test_gpu_timestamp_unavailable(self):
        rows = list(sample_rows())
        for row in rows:
            if row[1] == "CPU":
                row[5] = 0
        with self.assertRaisesRegex(ValueError, "timestamps unavailable"):
            self.samples(rows)

    def test_truncated_or_extra_field(self):
        row = next(sample_rows())
        for bad in (row[:-1], row + ["extra"]):
            with self.assertRaisesRegex(ValueError, "field count"):
                self.samples([bad])

    def test_wrong_header(self):
        path = self.table(reversed(report.SAMPLE_FIELDS), [])
        with self.assertRaisesRegex(ValueError, "unexpected columns"):
            report.read_samples(path)


class VisibilityTest(TableCase):
    def visibility(self, rows):
        return report.read_visibility(self.table(report.VISIBILITY_FIELDS, rows))

    def test_totals(self):
        data = self.visibility(visibility_rows())
        summary = report.summarize_visibility(data)
        self.assertEqual(summary["direct_instances"], 2_450_000)
        self.assertEqual(summary["indirect_instances"], 50_000)
        self.assertEqual(summary["zero_draw_frames"], 48)
        self.assertAlmostEqual(summary["skipped_fraction"], 48 / 49)

    def test_bad_selection(self):
        for column, value, reason in (
            (2, 49999, "capacity"),
            (3, -1, "indirect count"),
            (3, 50001, "indirect count"),
            (4, 1, "image mismatch"),
        ):
            with self.subTest(column=column, value=value):
                rows = list(visibility_rows())
                rows[17][column] = value
                with self.assertRaisesRegex(ValueError, reason):
                    self.visibility(rows)

    def test_missing_or_duplicated_frame(self):
        rows = list(visibility_rows())
        with self.assertRaisesRegex(ValueError, "incomplete visibility"):
            self.visibility(rows[1:])
        with self.assertRaisesRegex(ValueError, "duplicate reference"):
            self.visibility(rows + rows[:1])

    def test_empty_animation(self):
        rows = list(visibility_rows())
        rows[24][3] = 0
        with self.assertRaisesRegex(ValueError, "no live particles"):
            self.visibility(rows)

    def test_residual(self):
        for i in (0, 48):
            rows = list(visibility_rows())
            rows[i][3] = 1
            with self.assertRaisesRegex(ValueError, "residual"):
                self.visibility(rows)


class ImageTest(TableCase):
    def setUp(self):
        super().setUp()
        self.frames = self.root / "frames"
        self.frames.mkdir()
        blank = report.BACKGROUND * (report.WIDTH * report.HEIGHT)
        for i in range(49):
            data = blank if i == 48 else bytes([i]) + blank[1:]
            (self.frames / f"{i:02d}.ppm").write_bytes(report.PPM_HEADER + data)

    def test_digest_comparison(self):
        hashes = report.verify_images(self.frames)
        manifest = self.root / "frame-sha256.json"
        manifest.write_text(json.dumps(hashes))
        self.assertEqual(report.verify_images(self.frames, manifest), hashes)
        hashes["20.ppm"] = "0" * 64
        manifest.write_text(json.dumps(hashes))
        with self.assertRaisesRegex(ValueError, "digest mismatch"):
            report.verify_images(self.frames, manifest)

    def test_truncated_image(self):
        (self.frames / "01.ppm").write_bytes(report.PPM_HEADER)
        with self.assertRaisesRegex(ValueError, "truncated"):
            report.verify_images(self.frames)

    def test_residual_image(self):
        (self.frames / "48.ppm").write_bytes((self.frames / "00.ppm").read_bytes())
        with self.assertRaisesRegex(ValueError, "terminal image"):
            report.verify_images(self.frames)

    def test_missing_image(self):
        (self.frames / "21.ppm").unlink()
        with self.assertRaisesRegex(ValueError, "missing"):
            report.verify_images(self.frames)


if __name__ == "__main__":
    unittest.main()
