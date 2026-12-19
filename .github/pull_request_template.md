## What changed

<!-- One or two sentences. Link the issue/finding ID if there is one. -->

## Verification

- [ ] `make test-node test-python quality-guards`
- [ ] Admin: `flutter analyze && flutter test` (if `admin_app/` changed)
- [ ] Viewer: `flutter analyze && flutter test` (if `user_app/` changed)
- [ ] No secrets/keystores/generated platform trees committed
- [ ] Vercel usage not increased; loading impact considered
- [ ] Version bump + `CHANGELOG.md` entry (user-visible changes)
- [ ] Ratchet ceilings lowered / coverage floors raised where improved

## Release impact

<!-- None / needs publish_update / needs deploy. Publishing is main-only. -->
