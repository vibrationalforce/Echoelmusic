"""Private source cards enter the owner edition only after an exact-byte review."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0,str(Path(__file__).resolve().parents[1] / "Assistant"))
from owner_catalog import review


class OwnerReviewTests(unittest.TestCase):
    def setUp(self):
        self.work=tempfile.TemporaryDirectory()
        self.addCleanup(self.work.cleanup)
        self.root=Path(self.work.name)
        repo=self.root/"Example"
        (repo/"echoelai").mkdir(parents=True)
        self.repo=repo
        self.git("init","-q")
        self.git("config","user.name","Test")
        self.git("config","user.email","test@example.invalid")
        self.card={"schema":"echoelai-owner-cards/v1","cards":[{"title":"Stage","finding":"<sample>"}]}
        self.register=self.commit(self.card)
        self.base={"repositories":[{**self.register["repositories"][0],"approved_sha256":None}]}

    def git(self,*args):
        return subprocess.check_output(["git","-C",self.repo,*args],text=True).strip()

    def commit(self, card):
        raw=json.dumps(card).encode()
        (self.repo/"echoelai/export.json").write_bytes(raw)
        self.git("add","echoelai/export.json")
        self.git("commit","-qm","fixture")
        return {"repositories":[{"repo":"Example","sha":self.git("rev-parse","HEAD"),"visibility":"private","approved_sha256":hashlib.sha256(raw).hexdigest()}]}

    def test_pinned_input_even_after_worktree_changes(self):
        (self.repo/"echoelai/export.json").write_text("different")
        html, changed, cards=review(self.register,self.base,self.root)
        self.assertIn("&lt;sample&gt;",html[0]);self.assertEqual(changed,["Example"])

    def test_metadata_only_even_without_checkout(self):
        html,changed,cards=review(self.base,self.base,self.root/"absent")
        self.assertIn("Nur Revisionsstand",html[0]);self.assertEqual(changed,[])

    def test_lost_coverage_and_changed_digest_are_refused(self):
        for candidate in (self.base,{"repositories":[]},{"repositories":[{**self.register["repositories"][0],"approved_sha256":"0"*64}]}):
            with self.assertRaises(ValueError):review(candidate,self.register,self.root)

    def test_extra_action_field_is_refused(self):
        self.card["cards"][0]["action"]="open"
        with self.assertRaises(ValueError):review(self.commit(self.card),self.base,self.root)


if __name__=="__main__":
    unittest.main()
