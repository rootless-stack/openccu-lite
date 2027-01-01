"""Exercise the image selection used by the integration workflow."""

import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("pull-candidate-images.sh").resolve()
IMAGES = {
    "LITE": ("openccu-lite", "3"),
    "LOGIC": ("openccu-logic", "1"),
    "HMM": ("openccu-hmm", "4.0.1"),
}
REPOSITORY = "rootless-stack/openccu-lite"
DIGEST = "0123456789abcdef" * 4


class CandidateImagesTest(unittest.TestCase):
    def run_selection(self, built, digests=None):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            env = dict(os.environ, GITHUB_REPOSITORY=REPOSITORY)
            for key, (name, _) in IMAGES.items():
                env[key + "_BUILT"] = "true" if key in built else "false"
                env[key + "_CANDIDATE"] = (
                    f"ghcr.io/{REPOSITORY}/{name}:sha-test-p1" if key in built else ""
                )
                if key in built and (digests is None or key in digests):
                    artifact = directory / name
                    artifact.mkdir()
                    (artifact / "candidate.digest").write_text(
                        (DIGEST if digests is None else digests[key]) + "\n"
                    )
            mock = directory / "docker"
            mock.write_text(
                """#!/bin/sh
case "$1" in
    compose) printf '%s\n' '{"services":{"occulited":{"image":"ghcr.io/rootless-stack/openccu-lite:3"},"logic":{"image":"ghcr.io/rootless-stack/openccu-logic:1"},"hmm":{"image":"ghcr.io/rootless-stack/openccu-hmm:4.0.1"}}}' ;;
    pull) printf '%s\n' "$2" >> "$PULL_LOG" ;;
    *) exit 99 ;;
esac
"""
            )
            mock.chmod(0o755)
            outputs = directory / "github-env"
            pulls = directory / "pulls"
            env.update(
                CANDIDATE_DIR=tmp,
                GITHUB_ENV=str(outputs),
                PATH=f"{tmp}:{env['PATH']}",
                PULL_LOG=str(pulls),
            )
            result = subprocess.run(
                ["bash", SCRIPT], env=env, capture_output=True, text=True, check=False
            )
            return (
                result,
                outputs.read_text().splitlines() if outputs.exists() else [],
                pulls.read_text().splitlines() if pulls.exists() else [],
            )

    def test_build_matrix_uses_candidates_only_for_built_images(self):
        for built in (set(), {"LITE"}, {"LOGIC"}, {"HMM"}, set(IMAGES)):
            with self.subTest(built=built):
                result, outputs, pulls = self.run_selection(built)
                self.assertEqual(result.returncode, 0, result.stderr)
                expected = {
                    key: (
                        f"ghcr.io/{REPOSITORY}/{name}@sha256:{DIGEST}"
                        if key in built
                        else f"ghcr.io/rootless-stack/{name}:{tag}"
                    )
                    for key, (name, tag) in IMAGES.items()
                }
                self.assertEqual(
                    outputs, [f"{key}_IMAGE={ref}" for key, ref in expected.items()]
                )
                self.assertEqual(pulls, list(expected.values()))

    def test_missing_or_invalid_candidate_digest_fails_closed(self):
        for digests in ({}, {"LITE": "not-a-digest"}):
            with self.subTest(digests=digests):
                result, outputs, pulls = self.run_selection({"LITE"}, digests)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(outputs, [])
                self.assertEqual(pulls, [])


if __name__ == "__main__":
    unittest.main()
