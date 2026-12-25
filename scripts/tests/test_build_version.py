import pathlib
import re
import subprocess
import tempfile
import unittest


SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'build-provenance.sh'


class BuildVersionTests(unittest.TestCase):
    def test_versions_follow_tags_and_source_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            repo = root / 'repo'
            repo.mkdir()
            output = root / 'output'

            def git(*arguments):
                return subprocess.check_output(['git', '-C', str(repo), *arguments], text=True).strip()

            def version():
                subprocess.run(['sh', str(SCRIPT), str(repo), str(output)], check=True)
                return (output / 'CompiledBuildProvenance.swift').read_text().splitlines()[2].strip()

            self.assertEqual(version(), 'static let version: String? = nil')
            git('init', '-q')
            git('config', 'user.email', 'test@example.com')
            git('config', 'user.name', 'Test')
            (repo / 'Sources').mkdir()
            source = repo / 'Sources' / 'example.swift'
            source.write_text('initial')
            git('add', '.')
            git('commit', '-qm', 'Initial')
            self.assertEqual(version(), 'static let version: String? = nil')
            git('tag', '1.2.3')
            self.assertEqual(version(), 'static let version: String? = "1.2.3"')
            source.write_text('changed')
            self.assertEqual(version(), 'static let version: String? = "1.2.3+dirty"')
            git('commit', '-qam', 'Change')
            revision = git('rev-parse', '--short=12', 'HEAD')
            expected = f'1.2.3+1.g{revision}'
            self.assertEqual(version(), f'static let version: String? = "{expected}"')
            source.write_text('changed again')
            self.assertEqual(version(), f'static let version: String? = "{expected}.dirty"')

    def test_only_the_release_stamp_leaves_the_tree_clean(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            repo = root / 'repo'
            sources = repo / 'Sources' / 'AmooCore'
            sources.mkdir(parents=True)
            output = root / 'output'
            version_file = sources / 'Version.swift'
            other = sources / 'Other.swift'
            committed = (SCRIPT.parents[1] / 'Sources' / 'AmooCore' / 'Version.swift').read_text()
            stamped = re.sub(r'(static let current = ).*', r'\1"9.8.7"', committed)
            stamped = re.sub(r'(static let releaseVersion = )"[^"]*"', r'\1"9.8.7"', stamped)
            self.assertIn('static let current = "9.8.7"', stamped)
            self.assertIn('static let releaseVersion = "9.8.7"', stamped)

            def git(*arguments):
                subprocess.run(['git', '-C', str(repo), *arguments], check=True, stdout=subprocess.DEVNULL)

            def dirty():
                subprocess.run(['sh', str(SCRIPT), str(repo), str(output)], check=True)
                generated = (output / 'CompiledBuildProvenance.swift').read_text()
                return 'static let dirty = "true"' in generated

            git('init', '-q')
            git('config', 'user.email', 'test@example.com')
            git('config', 'user.name', 'Test')
            version_file.write_text(committed)
            other.write_text('initial')
            (repo / 'scripts').mkdir()
            (repo / 'scripts' / 'build-provenance.sh').write_text(SCRIPT.read_text())
            git('add', '.')
            git('commit', '-qm', 'Initial')
            self.assertFalse(dirty())

            version_file.write_text(stamped)
            self.assertFalse(dirty())
            git('add', '.')
            self.assertFalse(dirty())

            version_file.write_text(stamped + 'let extra = 1\n')
            self.assertTrue(dirty())
            version_file.write_text(committed.replace('?? releaseVersion', '?? "unknown"'))
            self.assertTrue(dirty())
            version_file.unlink()
            self.assertTrue(dirty())

            version_file.write_text(stamped)
            other.write_text('changed')
            self.assertTrue(dirty())
