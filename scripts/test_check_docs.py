#!/usr/bin/env python3
"""Unit tests for scripts/check-docs.py (Python 3.9+, stdlib only)."""

import importlib.util
import io
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "check-docs.py"
SPEC = importlib.util.spec_from_file_location("check_docs", SCRIPT)
check_docs = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(check_docs)


class Tree:
    """A throwaway repo root with the doc folders the gardener reads."""

    def __init__(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        (self.root / "docs" / "specs").mkdir(parents=True)
        (self.root / "docs" / "design").mkdir(parents=True)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def close(self):
        self._tmp.cleanup()


class LinkTests(unittest.TestCase):
    def setUp(self):
        self.tree = Tree()

    def tearDown(self):
        self.tree.close()

    def test_relative_link_must_exist(self):
        self.tree.write("AGENTS.md", "[ok](docs/MAP.md) [bad](docs/NOPE.md)\n")
        self.tree.write("docs/MAP.md", "# Map\n")
        errors = check_docs.check_links(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("docs/NOPE.md", errors[0])

    def test_links_are_relative_to_their_own_file(self):
        self.tree.write("docs/specs/deck.md", "[map](../MAP.md)\n")
        self.tree.write("docs/MAP.md", "# Map\n")
        self.assertEqual(check_docs.check_links(self.tree.root), [])

    def test_external_links_and_anchors_are_ignored(self):
        self.tree.write(
            "README.md",
            "[web](https://example.com/x.md)\n"
            "[mail](mailto:a@example.com)\n"
            "[here](#section)\n"
            "[ok](docs/MAP.md#glossary)\n",
        )
        self.tree.write("docs/MAP.md", "# Map\n")
        self.assertEqual(check_docs.check_links(self.tree.root), [])

    def test_title_angle_brackets_and_fragments(self):
        self.tree.write("README.md", '[doc](<docs/My Map.md> "title")\n')
        self.tree.write("docs/My Map.md", "# Map\n")
        self.assertEqual(check_docs.check_links(self.tree.root), [])

    def test_fenced_and_inline_code_are_not_links(self):
        self.tree.write(
            "AGENTS.md",
            "```\n[bad](docs/NOPE.md)\n```\n"
            "`[also bad](docs/NOPE2.md)`\n"
            "[ok](docs/MAP.md)\n",
        )
        self.tree.write("docs/MAP.md", "# Map\n")
        self.assertEqual(check_docs.check_links(self.tree.root), [])


class DesignStatusTests(unittest.TestCase):
    def setUp(self):
        self.tree = Tree()

    def tearDown(self):
        self.tree.close()

    def banner(self, status):
        return "# A design\n\n> **Status: {}**\n\nBody.\n".format(status)

    def test_every_design_needs_a_banner(self):
        self.tree.write("docs/design/ok.md", self.banner("archived (historical design)"))
        self.tree.write("docs/design/bad.md", "# A design\n\nBody.\n")
        errors = check_docs.check_design_status(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("bad.md", errors[0])

    def test_banner_must_be_the_line_after_the_title(self):
        self.tree.write(
            "docs/design/late.md",
            "# A design\n\nA paragraph first.\n\n> **Status: archived**\n",
        )
        errors = check_docs.check_design_status(self.tree.root)
        self.assertEqual(len(errors), 1)

    def test_non_archived_doc_may_not_claim_no_code_was_written(self):
        self.tree.write(
            "docs/design/live.md",
            self.banner("active contract") + "\nThis is a design: no code was written.\n",
        )
        errors = check_docs.check_design_status(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("no code was written", errors[0])

    def test_archived_doc_may_keep_the_historical_claim(self):
        self.tree.write(
            "docs/design/old.md",
            self.banner("archived (historical design)")
            + "\nThis is a design: no code was written.\n",
        )
        self.assertEqual(check_docs.check_design_status(self.tree.root), [])

    def test_active_contract_without_the_claim_passes(self):
        self.tree.write("docs/design/mcp.md", self.banner("active contract"))
        self.assertEqual(check_docs.check_design_status(self.tree.root), [])


class SpecCountTests(unittest.TestCase):
    def setUp(self):
        self.tree = Tree()

    def tearDown(self):
        self.tree.close()

    def test_counts_clarifications_and_untested(self):
        self.tree.write(
            "docs/specs/a.md",
            "- [NEEDS CLARIFICATION] one\n| X | untested |\n| Y | untested |\n",
        )
        self.tree.write("docs/specs/b.md", "- [NEEDS CLARIFICATION] two\n")
        self.tree.write("docs/specs/TEMPLATE.md", "- [NEEDS CLARIFICATION] <question>\n")
        self.tree.write("docs/specs/README.md", "Marks [NEEDS CLARIFICATION] and untested.\n")
        total, clarifications, untested = check_docs.spec_counts(self.tree.root)
        self.assertEqual((total, clarifications, untested), (2, 2, 2))

    def test_clarifications_fail_only_with_the_flag(self):
        self.tree.write("docs/specs/a.md", "- [NEEDS CLARIFICATION] one\n")
        with redirect_stdout(io.StringIO()):
            self.assertEqual(check_docs.run(self.tree.root, False), 0)
            self.assertEqual(check_docs.run(self.tree.root, True), 1)


class RowIdTests(unittest.TestCase):
    """A spec row ID names exactly one requirement (issue #434)."""

    def setUp(self):
        self.tree = Tree()

    def tearDown(self):
        self.tree.close()

    def test_two_rows_with_one_id_in_a_spec_fail(self):
        self.tree.write(
            "docs/specs/app-windows.md",
            "| ID | Requirement | Proof |\n"
            "|---|---|---|\n"
            "| WIN-61 | the band the chrome owns | proof |\n"
            "| WIN-87 | the encoder bench switches | proof |\n"
            "| WIN-61 | the reference chain | proof |\n",
        )
        errors = check_docs.check_row_ids(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("app-windows.md:5", errors[0])
        self.assertIn("WIN-61", errors[0])
        self.assertIn("line 3", errors[0])

    def test_distinct_ids_pass(self):
        self.tree.write(
            "docs/specs/a.md",
            "| ID | Requirement | Proof |\n"
            "|---|---|---|\n"
            "| WIN-1 | one | proof |\n"
            "| WIN-2 | two | proof |\n",
        )
        self.assertEqual(check_docs.check_row_ids(self.tree.root), [])

    def test_a_second_row_on_one_line_is_seen(self):
        self.tree.write(
            "docs/specs/a.md",
            "| DECK-3 | one | proof || DECK-4 | two | proof |\n"
            "| DECK-4 | three | proof |\n",
        )
        errors = check_docs.check_row_ids(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("DECK-4", errors[0])

    def test_an_id_defined_by_two_specs_fails(self):
        self.tree.write("docs/specs/a.md", "| WIN-1 | one | proof |\n")
        self.tree.write("docs/specs/b.md", "| WIN-1 | two | proof |\n")
        errors = check_docs.check_row_ids(self.tree.root)
        self.assertEqual(len(errors), 1)
        self.assertIn("a.md:1", errors[0])
        self.assertIn("b.md:1", errors[0])

    def test_a_convention_row_may_repeat_across_specs(self):
        self.tree.write(
            "docs/specs/a.md",
            "| CONV-MAC-01 | applies: WIN-1 |\n| CONV-MAC-02 | WIN-2 |\n",
        )
        self.tree.write(
            "docs/specs/b.md",
            "| CONV-MAC-01 | applies: WIN-1 |\n| CONV-MAC-02 | WIN-2 |\n",
        )
        self.assertEqual(check_docs.check_row_ids(self.tree.root), [])

    def test_meta_docs_are_not_requirement_rows(self):
        self.tree.write("docs/specs/TEMPLATE.md", "| WIN-1 | <requirement> | <proof> |\n")
        self.tree.write("docs/specs/README.md", "| WIN-1 | an example row |\n")
        self.tree.write("docs/specs/a.md", "| WIN-1 | one | proof |\n")
        self.assertEqual(check_docs.check_row_ids(self.tree.root), [])

    def test_run_fails_on_a_duplicate_row_id(self):
        self.tree.write(
            "docs/specs/a.md",
            "| WIN-61 | one | proof |\n"
            "| WIN-61 | two | proof |\n",
        )
        with redirect_stdout(io.StringIO()):
            self.assertEqual(check_docs.run(self.tree.root, False), 1)


if __name__ == "__main__":
    unittest.main()
