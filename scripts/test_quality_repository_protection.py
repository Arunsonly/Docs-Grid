import unittest
from quality_repository_protection import legacy_checks,rules_checks

class ProtectionTests(unittest.TestCase):
    def test_actual_settings_required(self):
        self.assertFalse(legacy_checks(None))
        base={"required_status_checks":{"contexts":["DocsGrid Quality Gate"],"strict":True},
              "enforce_admins":{"enabled":True},"allow_force_pushes":{"enabled":False},
              "allow_deletions":{"enabled":False},"required_pull_request_reviews":{"required_approving_review_count":1}}
        self.assertTrue(legacy_checks(base))
        self.assertFalse(legacy_checks({**base,"enforce_admins":{"enabled":False}}))

    def test_rulesets_need_no_bypass_evidence(self):
        rules=[{"type":t,"ruleset_id":1} for t in ("non_fast_forward","deletion","pull_request")]
        rules.append({"type":"required_status_checks","ruleset_id":1,"parameters":{
            "strict_required_status_checks_policy":True,"required_status_checks":[{"context":"DocsGrid Quality Gate"}]}})
        self.assertTrue(rules_checks(rules,[{"id":1,"bypass_actors":[]}]))
        self.assertFalse(rules_checks(rules,[{"id":1}]))
        self.assertFalse(rules_checks(rules,[{"id":1,"bypass_actors":[{"actor_id":1}]}]))
