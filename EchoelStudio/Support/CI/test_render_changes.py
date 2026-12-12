import unittest
from check_render_changes import additions, fingerprint


class RenderChanges(unittest.TestCase):
    def test_move_replace_and_duplicate(self):
        item = dict(file="Kernel.swift", function="render", text="list.append(x)", line=5, **{"class": "allocation"})
        baseline = [fingerprint(item)]
        self.assertFalse(additions([dict(item, line=7)], baseline))
        self.assertTrue(additions([dict(item, text="list.append(y)")], baseline))
        self.assertTrue(additions([item, item], baseline))
        self.assertTrue(additions([dict(item, **{"class": "lock"})], baseline))


if __name__ == "__main__":
    unittest.main()
