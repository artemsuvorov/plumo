# git_backend

M5 spike, not part of the Plumo app. Evaluates a Git backend for Plumo's
sync against the plan under "M5" in `docs/09-milestones.md`. Results:
`docs/spikes/M5-git-backend.md`.

The spike depends on Plumo through a path dependency, so it can apply
merged contents through Plumo's own storage. Plumo never depends on the
spike, and Plumo's `pubspec.yaml` gets no Git package until an ADR accepts
one.

Tests:

```bash
flutter test
```

Credentials for the remote tests (slice 4 onward) come from the environment
or from `spikes/git_backend/.secrets.local` (git-ignored); never commit them.
