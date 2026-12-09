"""Check the job-level Magic catalog publication boundary offline."""
import re
import unittest
from pathlib import Path


WORKFLOW = Path(__file__).resolve().parents[2] / '.github/workflows/magic-catalog.yml'


def job(workflow, name):
    body = workflow.split(f'  {name}:\n', 1)[1]
    return re.split(r'(?m)^  [\w-]+:\n', body, maxsplit=1)[0]


def condition(body):
    return ' '.join(re.search(r'    if: >-\n((?:      .*\n)+)', body).group(1).split())


class MagicCatalogWorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = WORKFLOW.read_text()
        cls.prepare = cls.text.split('  prepare-production:\n', 1)[1].split('  publish-production:\n', 1)[0]
        cls.publish = cls.text.split('  publish-production:\n', 1)[1].split('  publish-r2-catalog:\n', 1)[0]
        cls.r2_publish = cls.text.split('  publish-r2-catalog:\n', 1)[1].split('  backup-firebase-catalog:\n', 1)[0]
        cls.backup = job(cls.text, 'backup-firebase-catalog')
        cls.condition = re.search(r'    if: >-\n((?:      .*\n)+)', cls.publish).group(1).strip()

    def eligible(self, event, publish, changes, approval, change_class):
        values = {
            'github.event_name': event,
            'inputs.publish': publish,
            'needs.prepare-production.outputs.has_changes': changes,
            'needs.prepare-production.outputs.requires_approval': approval,
            'needs.prepare-production.outputs.change_class': change_class,
        }
        expression = ' '.join(self.condition.split())
        expression = re.sub(r"(?<!')\btrue\b(?!')", 'True', expression)
        for name in sorted(values, key=len, reverse=True):
            expression = expression.replace(name, repr(values[name]))
        expression = expression.replace('&&', ' and ').replace('||', ' or ')
        self.assertRegex(expression, r"^[\s\w'()=]+$")
        return eval(expression, {'__builtins__': {}}, {})

    def test_schedule_never_builds_or_publishes_retired_magic_v1(self):
        # D3: the daily schedule must not recreate the retired magic/v1 path.
        for change_class in ('contentOnly', 'newSet', 'authority', 'unknown', 'none', ''):
            for changes in ('true', 'false', ''):
                for approval in ('true', 'false', ''):
                    with self.subTest(change_class=change_class, changes=changes, approval=approval):
                        self.assertFalse(self.eligible('schedule', False, changes, approval, change_class))
        self.assertEqual(condition(self.prepare), "github.event_name == 'workflow_dispatch' && inputs.publish == true")
        # The v2 schedule and the shared validation still run daily.
        self.assertIn("github.event_name == 'schedule'", job(self.text, 'prepare-v2'))
        self.assertNotIn('\n    if:', job(self.text, 'validate').split('    steps:')[0])

    def test_manual_publication_requires_explicit_request_and_changes(self):
        for change_class in ('contentOnly', 'newSet', 'authority', 'unknown'):
            self.assertTrue(self.eligible('workflow_dispatch', True, 'true', 'true', change_class))
            self.assertFalse(self.eligible('workflow_dispatch', False, 'true', 'true', change_class))
            self.assertFalse(self.eligible('workflow_dispatch', True, 'false', 'true', change_class))
            self.assertFalse(self.eligible('pull_request', True, 'true', 'false', change_class))

    def test_signing_check_is_manual_protected_and_uploads_nothing(self):
        check = self.text.split('  check-signing:\n', 1)[1].split('  sign-v2-genesis:\n', 1)[0]
        condition = ' '.join(re.search(r'    if: >-\n((?:      .*\n)+)', check).group(1).split())
        self.assertEqual(condition, "github.event_name == 'workflow_dispatch' && "
                                    "inputs.check_signing == true && inputs.publish != true")
        self.assertIn('      name: magic-catalog-production\n', check)
        self.assertNotIn('magic-catalog-production-auto', check)
        self.assertIn('--trusted-keys-file Config/MagicCatalogProduction.xcconfig', check)
        for forbidden in ('R2_', 'FIREBASE_', 'aws ', 'r2_catalog_publish', 'upload-artifact', 'current.json?'):
            self.assertNotIn(forbidden, check)
        # A signing check alone must never make the publish jobs eligible.
        self.assertNotIn('check_signing', self.prepare + self.publish)

    def test_genesis_signing_is_manual_protected_and_never_hosts(self):
        job = self.text.split('  sign-v2-genesis:\n', 1)[1].split('  prepare-production:\n', 1)[0]
        condition = ' '.join(re.search(r'    if: >-\n((?:      .*\n)+)', job).group(1).split())
        self.assertEqual(condition, "github.event_name == 'workflow_dispatch' && "
                                    "inputs.sign_v2_genesis == true && inputs.publish != true")
        self.assertIn('      name: magic-catalog-production\n', job)
        self.assertNotIn('magic-catalog-production-auto', job)
        self.assertIn('scripts/sign_magic_v2_genesis.sh', job)
        for forbidden in ('R2_', 'FIREBASE_', 'aws ', 'r2_catalog_publish', 'MAGIC_CATALOG_PUBLISH', 'firebase'):
            self.assertNotIn(forbidden, job)
        self.assertNotIn('sign_v2_genesis', self.prepare + self.publish)

    def test_candidate_retention_and_publication_safeguards_remain(self):
        for expected in ('actions/upload-artifact@v4', 'Manual publication is required',
                         'validated candidate is retained as an artifact',
                         '::warning title=Magic catalog needs manual publication::',
                         'authority|newSet|unknown)', 'publish_environment="magic-catalog-production"'):
            self.assertIn(expected, self.prepare)
        for expected in ('name: ${{ needs.prepare-production.outputs.publish_environment }}',
                         'scripts/verify_magic_publication_environment.sh --signing-only',
                         'candidate_manifest_sha256', 'shasum -a 256 -c',
                         '--trusted-keys-file Config/MagicCatalogProduction.xcconfig',
                         '--write-catalog-metadata'):
            self.assertIn(expected, self.publish)
        self.assertNotIn('FIREBASE_', self.publish)
        for expected in ('environment: r2-catalog-production', 'group: scanstash-catalog-r2-hosting',
                         'cancel-in-progress: false', '--primary-catalog magic/v1'):
            self.assertIn(expected, self.r2_publish)
        self.assertNotIn('FIREBASE_', self.r2_publish)
        for expected in ('group: scanstash-catalog-production-hosting', 'cancel-in-progress: false',
                         'scripts/restore_catalog_hosting_site.sh', 'market_price_rollback.py sync-r2',
                         'The verified R2 catalog publication remains active.'):
            self.assertIn(expected, self.backup)
        self.assertIn('test_magic_catalog_workflow.py', self.text)


class MagicV2WorkflowTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = WORKFLOW.read_text()
        cls.prepare = job(cls.text, 'prepare-v2')
        cls.sign = job(cls.text, 'sign-v2')
        cls.genesis = job(cls.text, 'approve-v2-genesis')
        cls.publish = job(cls.text, 'publish-r2-v2')

    def test_every_v2_job_requires_the_off_switch_and_main(self):
        for body in (self.prepare, self.sign, self.genesis, self.publish):
            self.assertIn("vars.MAGIC_V2_PUBLISHING == 'enabled'", condition(body))
            self.assertIn("github.ref == 'refs/heads/main'", condition(body))
            self.assertIn('runs-on: macos-15', body)

    def test_fetch_is_authenticated_before_an_unsigned_tree_can_reach_the_builder(self):
        self.assertNotRegex(self.prepare, r'(?m)^    environment:')
        self.assertNotIn('secrets.', self.prepare)
        self.assertLess(self.prepare.index('magic_v2_release.py fetch'), self.prepare.index(' verify-v2 '))
        self.assertLess(self.prepare.index(' verify-v2 '), self.prepare.index('scripts/build_magic_catalog.py'))
        for expected in ('--bundled-anchor', 'live=absent', 'live=present', 'catalog_parity.py magic',
                         'candidate_artifact:', 'SHA256SUMS'):
            self.assertIn(expected, self.prepare)

    def test_signing_routes_schedule_and_dispatch_across_all_change_classes(self):
        original = condition(self.sign)
        for event in ('schedule', 'workflow_dispatch', 'pull_request'):
            for change in ('none', 'auto', 'review', 'unknown'):
                for manual in (False, True):
                    with self.subTest(event=event, change=change, manual=manual):
                        values = {
                            'vars.MAGIC_V2_PUBLISHING': 'enabled',
                            'github.ref': 'refs/heads/main',
                            'github.event_name': event,
                            'needs.prepare-v2.outputs.change_class': change,
                            'needs.prepare-v2.outputs.live': 'present',
                            'inputs.publish_v2': manual,
                            'inputs.publish_v2_genesis': False,
                            'inputs.publish': False,
                            'inputs.check_signing': False,
                            'inputs.sign_v2_genesis': False,
                        }
                        expression = re.sub(r"(?<!')\btrue\b(?!')", 'True', original)
                        for key in sorted(values, key=len, reverse=True):
                            expression = expression.replace(key, repr(values[key]))
                        expression = expression.replace('&&', ' and ').replace('||', ' or ')
                        self.assertRegex(expression, r"^[\s\w'/()=!^-]+$")
                        expected = (event == 'schedule' and change == 'auto'
                                    or event == 'workflow_dispatch' and manual and change in ('auto', 'review'))
                        self.assertEqual(eval(expression, {'__builtins__': {}}, {}), expected)
        self.assertIn('--signing-only', self.sign)
        self.assertIn('shasum -a 256 -c SHA256SUMS', self.sign)
        self.assertIn('--previous-pointer', self.sign)
        for forbidden in ('R2_', 'FIREBASE_', 'aws ', '--primary-catalog'):
            self.assertNotIn(forbidden, self.sign)

    def test_genesis_requires_manual_approval_without_signing_again(self):
        self.assertIn('environment: magic-catalog-production', self.genesis)
        self.assertIn("github.event_name == 'workflow_dispatch'", condition(self.genesis))
        self.assertIn('--genesis true', self.genesis)
        self.assertIn('magic-publisher/v2-genesis-pointer.json', self.genesis)
        self.assertNotIn('MAGIC_CATALOG_SIGNING_KEY', self.genesis)
        for body in (self.prepare, self.sign, self.genesis):
            for flag in ('publish', 'check_signing', 'sign_v2_genesis'):
                self.assertIn(f'inputs.{flag} != true', condition(body))

    def test_publication_uses_the_production_host_and_shared_r2_queue(self):
        for expected in ('environment: r2-catalog-production', 'group: scanstash-catalog-r2-hosting',
                         # The namespace, anchors and --verify-all come from the shared tool (test_publish_catalog).
                         'scripts/publish_catalog.py magic publish', '--public-base "$MAGIC_V2_PRODUCTION_ORIGIN"',
                         'mode=(--genesis)'):
            self.assertIn(expected, self.publish)
        self.assertIn('MAGIC_V2_PRODUCTION_ORIGIN: https://catalog.scan-stash.com', self.text)
        for forbidden in ('FIREBASE_', 'market-prices', 'MAGIC_CATALOG_SIGNING_KEY'):
            self.assertNotIn(forbidden, self.publish)

    def test_v1_jobs_do_not_consume_new_dispatch_inputs(self):
        for name in ('check-signing', 'sign-v2-genesis', 'prepare-production', 'publish-production',
                     'publish-r2-catalog', 'backup-firebase-catalog'):
            self.assertNotRegex(job(self.text, name), r'inputs\.publish_v2(?:_genesis)?\b')


if __name__ == '__main__':
    unittest.main()
