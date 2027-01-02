"""Тесты инструмента donor_sync (только stdlib, unittest)."""

from __future__ import annotations

import copy
import hashlib
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import donor_sync  # noqa: E402


def _fixture_bytes(entry_id: str, version: int = 1) -> bytes:
    return f"donor:{entry_id}:v{version}\n".encode("utf-8")


class DonorSyncTestBase(unittest.TestCase):
    def setUp(self) -> None:
        self._temp_dir = tempfile.TemporaryDirectory(prefix="donor_sync_test_")
        self.addCleanup(self._temp_dir.cleanup)
        self.root = Path(self._temp_dir.name)
        self._create_repo()

    def _create_repo(self) -> None:
        for spec in donor_sync.ENTRY_SPECS:
            data = _fixture_bytes(spec["id"])
            source = self.root / spec["source"]
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_bytes(data)
            target = self.root / spec["target"]
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)

    def _manifest_file(self) -> Path:
        return self.root / donor_sync.MANIFEST_REL

    def _write_initial_manifest(self) -> dict:
        manifest = donor_sync.build_manifest(self.root)
        donor_sync.write_manifest(self.root, manifest)
        return manifest

    def _source_path(self, entry_id: str) -> Path:
        spec = next(s for s in donor_sync.ENTRY_SPECS if s["id"] == entry_id)
        return self.root / spec["source"]

    def _target_path(self, entry_id: str) -> Path:
        spec = next(s for s in donor_sync.ENTRY_SPECS if s["id"] == entry_id)
        return self.root / spec["target"]

    def _snapshot_files(self, paths: list[Path]) -> dict[str, tuple[bytes, int]]:
        result: dict[str, tuple[bytes, int]] = {}
        for path in paths:
            if path.is_file():
                result[str(path)] = (path.read_bytes(), path.stat().st_mtime_ns)
            else:
                result[str(path)] = (b"<missing>", 0)
        return result

    def _all_target_and_manifest_paths(self) -> list[Path]:
        paths = [self.root / spec["target"] for spec in donor_sync.ENTRY_SPECS]
        paths.append(self._manifest_file())
        return paths

    def _run(self, *args: str) -> tuple[int, str, str]:
        stdout = io.StringIO()
        stderr = io.StringIO()
        with redirect_stdout(stdout), redirect_stderr(stderr):
            code = donor_sync.main(list(args))
        return code, stdout.getvalue(), stderr.getvalue()


class BuildManifestTests(DonorSyncTestBase):
    def test_build_manifest_has_entries_hashes_and_sizes(self) -> None:
        manifest = donor_sync.build_manifest(self.root, self.root / "donors")
        self.assertEqual(manifest["format"], 1)
        self.assertEqual(manifest["tool"], "donor_sync")
        self.assertEqual(manifest["version"], donor_sync.VERSION)
        self.assertEqual(len(manifest["entries"]), len(donor_sync.ENTRY_SPECS))
        by_id = {entry["id"]: entry for entry in manifest["entries"]}
        for spec in donor_sync.ENTRY_SPECS:
            entry = by_id[spec["id"]]
            target_data = (self.root / spec["target"]).read_bytes()
            self.assertEqual(entry["kind"], "file")
            self.assertEqual(entry["target"], spec["target"])
            self.assertEqual(entry["source"], spec["source"])
            self.assertEqual(entry["sha256"], hashlib.sha256(target_data).hexdigest())
            self.assertEqual(entry["size"], len(target_data))
        self.assertTrue(all("source_commit" not in e for e in manifest["entries"]))
        self.assertEqual(len(manifest["ports"]), len(donor_sync.PORT_ENTRIES))

    def test_build_manifest_is_deterministic_and_has_no_timestamps(self) -> None:
        first = donor_sync.build_manifest(self.root)
        second = donor_sync.build_manifest(self.root)
        text_first = donor_sync.serialize_manifest(first)
        text_second = donor_sync.serialize_manifest(second)
        self.assertEqual(text_first, text_second)
        self.assertTrue(text_first.endswith("\n"))
        self.assertFalse(text_first.endswith("\n\n"))
        self.assertTrue(text_first.startswith('{\n  "entries"'))
        data = json.loads(text_first)
        self.assertNotIn("generated", data)
        self.assertNotIn("timestamp", data)
        self.assertEqual(
            set(data.keys()), {"entries", "format", "ports", "tool", "version"}
        )
        self.assertNotIn("\\u", text_first)
        self.assertIn("Разбор XML-пресетов", text_first)
        # Повторная запись идентичного содержимого не меняет файл и его mtime.
        self.assertTrue(donor_sync.write_manifest(self.root, first))
        mtime_before = self._manifest_file().stat().st_mtime_ns
        self.assertFalse(donor_sync.write_manifest(self.root, second))
        self.assertEqual(self._manifest_file().stat().st_mtime_ns, mtime_before)

    def test_build_manifest_requires_existing_targets(self) -> None:
        target = self._target_path("fileconverter-settings-default")
        target.unlink()
        with self.assertRaises(donor_sync.DonorSyncError):
            donor_sync.build_manifest(self.root)
        code, _out, err = self._run("manifest", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("target не найден", err)

    def test_build_manifest_records_source_commit_from_git_files(self) -> None:
        git_dir = self.root / "donors" / "FileConverter" / ".git"
        (git_dir / "refs" / "heads").mkdir(parents=True)
        (git_dir / "HEAD").write_text("ref: refs/heads/main\n", encoding="utf-8")
        commit_fc = "a" * 40
        (git_dir / "refs" / "heads" / "main").write_text(commit_fc + "\n", encoding="utf-8")

        git_dir_it = self.root / "donors" / "ImageToolbox" / ".git"
        git_dir_it.mkdir(parents=True)
        (git_dir_it / "HEAD").write_text("ref: refs/heads/feature\n", encoding="utf-8")
        commit_it = "b" * 40
        (git_dir_it / "packed-refs").write_text(
            "# pack-refs with: peeled fully-peeled sorted\n"
            f"{commit_it} refs/heads/feature\n",
            encoding="utf-8",
        )
        manifest = donor_sync.build_manifest(self.root)
        entries = {entry["id"]: entry for entry in manifest["entries"]}
        self.assertEqual(entries["fileconverter-settings-default"]["source_commit"], commit_fc)
        self.assertEqual(entries["imagetoolbox-montserrat-regular"]["source_commit"], commit_it)

    def test_manifest_cli_does_not_touch_targets(self) -> None:
        before = self._snapshot_files(self._all_target_and_manifest_paths())
        code, out, err = self._run("manifest", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertIn("обновлён", out)
        self.assertTrue(self._manifest_file().is_file())
        after = self._snapshot_files(self._all_target_and_manifest_paths())
        for path, value in before.items():
            if path.endswith("sync_manifest.json"):
                continue
            self.assertEqual(after[path], value, path)

        # Расхождение источника с target отражается предупреждением, но
        # генерация манифеста не подменяет target и не переписывает манифест.
        manifest_bytes = self._manifest_file().read_bytes()
        source = self._source_path("fileconverter-preset-to24fpsmp4")
        source.write_bytes(_fixture_bytes("fileconverter-preset-to24fpsmp4", 2))
        code, out, err = self._run("manifest", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("без изменений", out)
        self.assertIn("источник отличается от target", err)
        self.assertEqual(self._manifest_file().read_bytes(), manifest_bytes)
        self.assertNotEqual(
            source.read_bytes(), self._target_path("fileconverter-preset-to24fpsmp4").read_bytes()
        )


class ValidationTests(DonorSyncTestBase):
    def test_unsafe_paths_rejected_by_validation(self) -> None:
        manifest = donor_sync.build_manifest(self.root)
        bad_targets = [
            "../escape.txt",
            "assets/../escape.txt",
            "/abs/path.txt",
            "C:/Windows/evil.txt",
            "assets\\evil.txt",
            "assets//double.txt",
            ".",
        ]
        for bad in bad_targets:
            with self.subTest(target=bad):
                broken = copy.deepcopy(manifest)
                broken["entries"][0]["target"] = bad
                with self.assertRaises(donor_sync.ManifestError):
                    donor_sync.validate_manifest(broken)
                with self.assertRaises(donor_sync.ManifestError):
                    donor_sync.safe_join(self.root, bad, "target")

        bad_sources = [
            "other/FileConverter/Settings.default.xml",
            "donors/../escape.xml",
            "donors/FileConverter/../../escape.xml",
            "/donors/FileConverter/x.xml",
        ]
        for bad in bad_sources:
            with self.subTest(source=bad):
                broken = copy.deepcopy(manifest)
                broken["entries"][0]["source"] = bad
                with self.assertRaises(donor_sync.ManifestError):
                    donor_sync.validate_manifest(broken)

    def test_malformed_manifest_entries_rejected(self) -> None:
        manifest = donor_sync.build_manifest(self.root)
        mutations = []
        broken = copy.deepcopy(manifest)
        broken["format"] = 2
        mutations.append(broken)
        broken = copy.deepcopy(manifest)
        broken["entries"][0]["sha256"] = "not-a-hash"
        mutations.append(broken)
        broken = copy.deepcopy(manifest)
        broken["entries"][0]["size"] = -1
        mutations.append(broken)
        broken = copy.deepcopy(manifest)
        broken["entries"][0]["size"] = True
        mutations.append(broken)
        broken = copy.deepcopy(manifest)
        broken["entries"][1]["id"] = broken["entries"][0]["id"]
        mutations.append(broken)
        broken = copy.deepcopy(manifest)
        broken["entries"][0]["source_commit"] = "xyz"
        mutations.append(broken)
        for index, broken in enumerate(mutations):
            with self.subTest(case=index):
                with self.assertRaises(donor_sync.ManifestError):
                    donor_sync.validate_manifest(broken)

    def test_check_rejects_manifest_with_path_traversal_without_touching_fs(self) -> None:
        manifest = self._write_initial_manifest()
        escaped = self.root.parent / "donor_sync_escape.txt"
        if escaped.exists():
            escaped.unlink()
        broken = copy.deepcopy(manifest)
        broken["entries"][0]["target"] = "../donor_sync_escape.txt"
        self._manifest_file().write_text(
            json.dumps(broken, ensure_ascii=False), encoding="utf-8"
        )
        code, _out, err = self._run("check", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("недопустимый сегмент пути", err)
        self.assertFalse(escaped.exists())
        code, _out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertFalse(escaped.exists())


class CheckTests(DonorSyncTestBase):
    def test_check_ok_without_donors(self) -> None:
        self._write_initial_manifest()
        shutil.rmtree(self.root / "donors")
        code, out, err = self._run("check", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertIn("Проверка пройдена: 6 записей", out)
        self.assertNotIn("FAIL", out)

    def test_check_detects_target_tamper_and_missing_target(self) -> None:
        self._write_initial_manifest()
        target = self._target_path("imagetoolbox-montserrat-regular")
        original = target.read_bytes()
        target.write_bytes(original + b"tamper")
        code, out, _err = self._run("check", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("[FAIL] imagetoolbox-montserrat-regular", out)
        self.assertIn("Проверка не пройдена: 1 из 6", out)

        target.write_bytes(original)
        target.unlink()
        code, out, _err = self._run("check", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("imagetoolbox-montserrat-regular", out)
        self.assertIn("target не найден", out)

    def test_check_fails_without_manifest(self) -> None:
        code, _out, err = self._run("check", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("манифест не найден", err)


class StatusTests(DonorSyncTestBase):
    def test_status_reports_all_states(self) -> None:
        self._write_initial_manifest()
        entry_id = "fileconverter-preset-to48ksampleratewav"
        source = self._source_path(entry_id)
        target = self._target_path(entry_id)
        original = target.read_bytes()

        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertEqual(out.count("[identical]"), len(donor_sync.ENTRY_SPECS))

        target.write_bytes(b"drift")
        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn(f"[modified (target drift)] {entry_id}", out)
        target.write_bytes(original)

        source.write_bytes(_fixture_bytes(entry_id, 2))
        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn(f"[outdated (source changed)] {entry_id}", out)
        source.write_bytes(original)

        target.unlink()
        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn(f"[missing-target] {entry_id}", out)
        target.write_bytes(original)

        source.unlink()
        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn(f"[missing-source] {entry_id}", out)

        shutil.rmtree(self.root / "donors")
        code, out, _err = self._run("status", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertEqual(out.count("[source-missing]"), len(donor_sync.ENTRY_SPECS))


class UpdateTests(DonorSyncTestBase):
    def test_update_copies_changed_source_and_updates_manifest(self) -> None:
        manifest = self._write_initial_manifest()
        entry_id = "fileconverter-settings-default"
        source = self._source_path(entry_id)
        target = self._target_path(entry_id)
        new_data = _fixture_bytes(entry_id, 2) + b"<xml/>\n"
        source.write_bytes(new_data)

        code, out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertEqual(target.read_bytes(), new_data)
        self.assertIn("выполнено: обновить: assets/donor/fileconverter/Settings.default.xml", out)
        self.assertIn("манифест обновлён", out)

        updated = donor_sync.load_manifest(self.root)
        by_id = {entry["id"]: entry for entry in updated["entries"]}
        self.assertEqual(by_id[entry_id]["sha256"], hashlib.sha256(new_data).hexdigest())
        self.assertEqual(by_id[entry_id]["size"], len(new_data))
        for entry in manifest["entries"]:
            if entry["id"] != entry_id:
                self.assertEqual(by_id[entry["id"]], entry)
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 0)

    def test_update_creates_missing_target_and_directories(self) -> None:
        manifest = self._write_initial_manifest()
        target_dir = self.root / "assets" / "donor" / "fileconverter"
        expected = {
            spec["id"]: (self.root / spec["source"]).read_bytes()
            for spec in donor_sync.ENTRY_SPECS
            if spec["target"].startswith("assets/donor/fileconverter/")
        }
        shutil.rmtree(target_dir)
        code, out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertIn("выполнено: создать", out)
        for spec in donor_sync.ENTRY_SPECS:
            if spec["id"] in expected:
                self.assertEqual(
                    (self.root / spec["target"]).read_bytes(), expected[spec["id"]]
                )
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 0)
        self.assertEqual(donor_sync.load_manifest(self.root)["entries"], manifest["entries"])

    def test_update_is_idempotent_without_rewriting_manifest(self) -> None:
        self._write_initial_manifest()
        entry_id = "imagetoolbox-montserrat-variable"
        source = self._source_path(entry_id)
        source.write_bytes(_fixture_bytes(entry_id, 2) + b"\x00\x01binary")
        first_code, first_out, first_err = self._run("update", "--root", str(self.root))
        self.assertEqual(first_code, 0, first_err)
        self.assertIn("выполнено: обновить", first_out)

        manifest_bytes = self._manifest_file().read_bytes()
        manifest_mtime = self._manifest_file().stat().st_mtime_ns
        target = self._target_path(entry_id)
        target_mtime = target.stat().st_mtime_ns

        second_code, second_out, second_err = self._run("update", "--root", str(self.root))
        self.assertEqual(second_code, 0, second_err)
        self.assertIn("Изменений: 0", second_out)
        self.assertIn("манифест без изменений", second_out)
        self.assertEqual(self._manifest_file().read_bytes(), manifest_bytes)
        self.assertEqual(self._manifest_file().stat().st_mtime_ns, manifest_mtime)
        self.assertEqual(target.stat().st_mtime_ns, target_mtime)

    def test_update_check_mode_exits_1_and_changes_nothing(self) -> None:
        self._write_initial_manifest()
        code, out, _err = self._run("update", "--root", str(self.root), "--check")
        self.assertEqual(code, 0)
        self.assertIn("Расхождений нет", out)

        entry_id = "fileconverter-preset-to24fpsmp4"
        source = self._source_path(entry_id)
        source.write_bytes(_fixture_bytes(entry_id, 2))
        before = self._snapshot_files(self._all_target_and_manifest_paths())
        code, out, err = self._run("update", "--root", str(self.root), "--check")
        self.assertEqual(code, 1)
        self.assertIn("[проверка] требуется обновить", out)
        self.assertIn("Ничего не изменено", out)
        self.assertEqual(err, "")
        self.assertEqual(
            self._snapshot_files(self._all_target_and_manifest_paths()), before
        )

        # Манифест устарел, но target уже совпадает с источником: --check тоже exit 1.
        source = self._source_path(entry_id)
        target = self._target_path(entry_id)
        source.write_bytes(_fixture_bytes(entry_id, 3))
        target.write_bytes(_fixture_bytes(entry_id, 3))
        before = self._snapshot_files(self._all_target_and_manifest_paths())
        code, out, _err = self._run("update", "--root", str(self.root), "--check")
        self.assertEqual(code, 1)
        self.assertIn("манифест требует обновления", out)
        self.assertEqual(
            self._snapshot_files(self._all_target_and_manifest_paths()), before
        )

    def test_update_dry_run_changes_nothing(self) -> None:
        manifest = self._write_initial_manifest()
        update_id = "imagetoolbox-montserrat-variable"
        create_id = "imagetoolbox-montserrat-regular"
        self._source_path(update_id).write_bytes(_fixture_bytes(update_id, 2))
        self._target_path(create_id).unlink()
        before = self._snapshot_files(self._all_target_and_manifest_paths())

        code, out, err = self._run("update", "--root", str(self.root), "--dry-run")
        self.assertEqual(code, 0, err)
        self.assertIn("[dry-run] будет обновить: assets/fonts/Montserrat-Variable.ttf", out)
        self.assertIn("[dry-run] будет создать: assets/fonts/Montserrat-Regular.ttf", out)
        self.assertIn("[dry-run] будет обновлён манифест", out)
        self.assertIn("ничего не записано", out)
        self.assertEqual(
            self._snapshot_files(self._all_target_and_manifest_paths()), before
        )
        # Манифест и target остались нетронутыми, значит check видит пропажу.
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 1)
        self.assertEqual(donor_sync.load_manifest(self.root)["entries"], manifest["entries"])

        apply_code, _apply_out, _apply_err = self._run("update", "--root", str(self.root))
        self.assertEqual(apply_code, 0)
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 0)

    def test_update_source_missing_keeps_target_and_warns(self) -> None:
        self._write_initial_manifest()
        entry_id = "fileconverter-preset-tolowbitratemp3"
        source = self._source_path(entry_id)
        target = self._target_path(entry_id)
        source.unlink()
        target_bytes = target.read_bytes()
        manifest_bytes = self._manifest_file().read_bytes()

        code, out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("Предупреждение", err)
        self.assertIn(entry_id, err)
        self.assertIn("источник недоступен", err)
        self.assertIn("Изменений: 0", out)
        self.assertEqual(target.read_bytes(), target_bytes)
        self.assertEqual(self._manifest_file().read_bytes(), manifest_bytes)
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 0)

        # Дрейф target при пропавшем источнике не чинится, но --check его видит.
        target.write_bytes(target_bytes + b"drift")
        code, out, _err = self._run("update", "--root", str(self.root), "--check")
        self.assertEqual(code, 1)
        self.assertIn("target отличается от манифеста", out)
        self.assertEqual(target.read_bytes(), target_bytes + b"drift")
        target.write_bytes(target_bytes)

        # Без всего каталога доноров поведение то же: записи сохраняются.
        shutil.rmtree(self.root / "donors")
        code, out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("Изменений: 0", out)
        self.assertEqual(err.count("Предупреждение"), len(donor_sync.ENTRY_SPECS))
        self.assertEqual(self._manifest_file().read_bytes(), manifest_bytes)

    def test_update_bootstraps_manifest_when_missing(self) -> None:
        expected = donor_sync.serialize_manifest(donor_sync.build_manifest(self.root))
        self._target_path("fileconverter-settings-default").unlink()
        code, out, err = self._run("update", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertIn("выполнено: создать", out)
        self.assertTrue(self._manifest_file().is_file())
        self.assertEqual(self._manifest_file().read_text(encoding="utf-8"), expected)
        check_code, _check_out, _check_err = self._run("check", "--root", str(self.root))
        self.assertEqual(check_code, 0)


class VerifyTests(DonorSyncTestBase):
    def test_verify_checks_targets_and_sources(self) -> None:
        self._write_initial_manifest()
        code, out, err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 0, err)
        self.assertIn("источник совпадает с target", out)

        source = self._source_path("fileconverter-settings-default")
        original = source.read_bytes()
        source.write_bytes(original + b"changed")
        code, out, _err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("источник отличается от target", out)
        source.write_bytes(original)

        target = self._target_path("fileconverter-settings-default")
        target.write_bytes(target.read_bytes() + b"drift")
        code, out, _err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 1)
        self.assertIn("[FAIL] fileconverter-settings-default", out)
        target.write_bytes(original)

        source.unlink()
        code, out, _err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("[WARN]", out)

    def test_verify_without_donors_falls_back_to_manifest_check(self) -> None:
        self._write_initial_manifest()
        shutil.rmtree(self.root / "donors")
        code, out, _err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 0)
        self.assertIn("сверка с донорами пропущена", out)

        self._target_path("fileconverter-settings-default").write_bytes(b"bad")
        code, _out, _err = self._run("verify", "--root", str(self.root))
        self.assertEqual(code, 1)


if __name__ == "__main__":
    unittest.main()
