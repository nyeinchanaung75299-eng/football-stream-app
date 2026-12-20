import importlib.util
import json
import pathlib
import unittest

spec = importlib.util.spec_from_file_location(
    'set_firebase_admin_claim',
    pathlib.Path(__file__).with_name('set_firebase_admin_claim.py'))
claim = importlib.util.module_from_spec(spec)
spec.loader.exec_module(claim)


class FakeFirebase:
    def __init__(self, claims):
        self.claims = dict(claims)
        self.updates = []
        self.concurrent = None

    def __call__(self, action, payload):
        if action == 'lookup':
            if self.concurrent is not None and self.updates == [] and getattr(self, '_lookups', 0) >= 1:
                self.claims = dict(self.concurrent)
                self.concurrent = None
            self._lookups = getattr(self, '_lookups', 0) + 1
            return {'users': [{'localId': payload['localId'][0],
                                'customAttributes': json.dumps(self.claims)}]}
        if action == 'update':
            self.updates.append(payload)
            self.claims = json.loads(payload['customAttributes'])
            return {}
        raise AssertionError(action)


class FirebaseClaimTests(unittest.TestCase):
    def test_set_preserves_existing_claims(self):
        fake = FakeFirebase({'role': 'authenticated', 'other': 1})
        self.assertTrue(claim.set_admin_claim(fake, 'uid1'))
        self.assertEqual(fake.claims, {'role': 'authenticated', 'other': 1, 'nca_admin': True})

    def test_set_requires_authenticated_role_and_is_idempotent(self):
        with self.assertRaises(SystemExit):
            claim.set_admin_claim(FakeFirebase({}), 'uid1')
        fake = FakeFirebase({'role': 'authenticated', 'nca_admin': True})
        self.assertFalse(claim.set_admin_claim(fake, 'uid1'))
        self.assertEqual(fake.updates, [])

    def test_revoke_removes_only_admin_claim(self):
        fake = FakeFirebase({'role': 'authenticated', 'nca_admin': True, 'other': 2})
        self.assertTrue(claim.set_admin_claim(fake, 'uid1', revoke=True))
        self.assertEqual(fake.claims, {'role': 'authenticated', 'other': 2})
        self.assertFalse(claim.set_admin_claim(fake, 'uid1', revoke=True))

    def test_concurrent_claim_change_aborts_without_writing(self):
        fake = FakeFirebase({'role': 'authenticated'})
        fake.concurrent = {'role': 'authenticated', 'other_writer': True}
        with self.assertRaisesRegex(SystemExit, 'changed concurrently'):
            claim.set_admin_claim(fake, 'uid1')
        self.assertEqual(fake.updates, [])


if __name__ == '__main__':
    unittest.main()
