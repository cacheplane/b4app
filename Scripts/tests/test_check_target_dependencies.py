"""Scripts/check_target_dependencies.py: a target depends on every module of the package it reaches."""
import pathlib
import sys
import unittest

SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import check_target_dependencies as check  # noqa: E402


class CheckTargetDependenciesTests(unittest.TestCase):
    def test_a_target_that_lists_all_it_reaches_passes(self):
        graph = {"Lib": set(), "Mid": {"Lib"}, "App": {"Mid", "Lib"}}
        self.assertEqual(check.problems(graph, {"App": {"Mid", "Lib", "Foundation"}}), [])

    def test_a_module_reached_through_another_must_be_listed_even_when_not_imported(self):
        graph = {"Lib": set(), "Mid": {"Lib"}, "App": {"Mid"}}
        self.assertEqual(check.problems(graph, {"App": {"Mid"}}),
                         ["App reaches Lib but does not depend on it"])

    def test_an_import_of_a_module_that_is_not_beneath_the_target_fails(self):
        graph = {"Lib": set(), "App": set()}
        self.assertEqual(check.problems(graph, {"App": {"Lib"}}),
                         ["App imports Lib, which is not beneath it: add the dependency"])

    def test_only_the_packages_own_targets_count(self):
        manifest = {"targets": [
            {"name": "Lib", "dependencies": []},
            {"name": "App", "dependencies": [
                {"byName": ["Lib", None]}, {"product": ["NIOCore", "swift-nio", None, None]},
                {"byName": ["Outside", None]}]},
            {"name": "Tests", "dependencies": [{"target": ["App", None]}]}]}
        self.assertEqual(check.declared(manifest), {"Lib": set(), "App": {"Lib"}, "Tests": {"App"}})

    def test_imports_are_read_with_their_attributes_and_kinds(self):
        text = ("import A\n@testable import B\n@_spi(Testing) public import C\nimport struct D.Thing\n"
                "#if os(iOS)\n  import E\n#endif\n// import F\nlet important = 1\n")
        self.assertEqual(check.imports(text), {"A", "B", "C", "D", "E"})


if __name__ == "__main__":
    unittest.main()
