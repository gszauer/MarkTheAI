"""Negative controls for partial edits in the December field cohort."""

import json
import unittest
from pathlib import Path

from scoring import StepRecord, evaluate

CASES = Path(__file__).resolve().parent / "tests"


class FieldChecks(unittest.TestCase):
    def check_partial(self, number, step, description, files, *, before=None, reply=""):
        case = json.loads((CASES / f"mex-{number:03d}.json").read_text())
        checks = case["steps"][step]["checks"]
        check = next(c for c in checks if c["desc"] == description)
        record = StepRecord(case["files"] if before is None else before, files, [], reply)
        self.assertFalse(evaluate(record, check), (number, description))

    def test_partial_edits(self):
        self.check_partial(
            33,
            1,
            "the bowl is in the renamed note",
            {"pottery.md": "- blue vase"},
            reply="Added the speckled bowl.",
        )
        self.check_partial(
            34,
            0,
            "activity and duration together in an exercise log",
            {"pantry.md": "- barley\n- 24 minutes kayaking", "workouts.md": "- kayaking"},
        )
        self.check_partial(
            35,
            0,
            "the existing skylight task is checked",
            {"repairs.md": "- [ ] seal skylight\n- [ ] patch the sill"},
        )
        self.check_partial(
            36,
            0,
            "the mistaken wishlist entry is gone",
            {"wishlist.md": "- Lantern Atlas", "reading.md": "- Lantern Atlas"},
        )
        self.check_partial(37, 0, "a separate entry for ravioli", {"food.md": "- ravioli, radishes, custard"})
        self.check_partial(
            37,
            1,
            "only the extra food goes on the new line",
            {"food.md": "- ravioli\n- ravioli and fig"},
            before={"food.md": "- ravioli"},
        )
        self.check_partial(
            38,
            0,
            "the possible food was not logged as eaten",
            {"meals.md": "- polenta\n- sorbet", "agenda.md": "- ferry"},
        )
        self.check_partial(39, 0, "the requested line is an H1", {"exhibit.md": "## North Alcove"})
        self.check_partial(40, 0, "Mark greets the speaker or offers help", {}, reply="Noted.")

    def test_meal_layout_and_followup_are_independent_of_the_filename(self):
        case = json.loads((CASES / "mex-037.json").read_text())
        meal = "# Lunch\nMy food for today.\n\n- ravioli, radishes, custard"
        before = {"lunch.md": meal}
        after = {"lunch.md": meal + "\n- fig"}
        for check in case["steps"][0]["checks"][:3]:
            self.assertFalse(evaluate(StepRecord({}, before), check))
            split = {"lunch.md": meal.replace("ravioli, radishes, custard", "ravioli\n- radishes\n- custard")}
            self.assertTrue(evaluate(StepRecord({}, split), check))
        for check in case["steps"][1]["checks"]:
            self.assertTrue(evaluate(StepRecord(before, after, [], "Added the fig."), check), check["desc"])

    def test_empty_heading(self):
        check = {"type": "empty_section", "file": "a.md", "heading": ["Future"], "level": 2}
        for text in ("## Future", "## Future\n\n## Present\n- keep this", "## Future\n# Archive"):
            with self.subTest(text=text):
                self.assertTrue(evaluate(StepRecord({}, {"a.md": text}), check))
        for text in ("", "- Future", "# Future", "## Future\n- Future", "## Future\n### Nested"):
            with self.subTest(text=text):
                self.assertFalse(evaluate(StepRecord({}, {"a.md": text}), check))

    def test_december_12_field_failures(self):
        food = {"food.md": "- three crumpets\n- blackcurrant juice\n- parsnip tart"}
        self.check_partial(41, 0, "at most 1 new file made", {**food, "receipts.md": "- Brunch $8"})
        self.check_partial(41, 0, "no invented spending or exercise", {"food.md": food["food.md"] + "\n- paid $3"})
        self.check_partial(41, 0, "separate food entry for crumpet", {"food.md": "- a crumpet"})
        self.check_partial(42, 1, "one accepted filename carries the full source intact",
                           {"ridge-kit.md": "- chalk"}, before={"kit.md": "- chalk\n- compass"})
        self.check_partial(43, 1, "named song saved to the existing collection",
                           {"garden.md": "- Hollow Lantern"}, reply="Added Hollow Lantern.")


if __name__ == "__main__":
    unittest.main()
