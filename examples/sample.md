# Aurora 2.0

Everything you need to ship the release, in **one page**. Read the
[rollout plan](plan.md) first, then the [checklist](#checklist).

> [!TIP]
> Press `/` to search, and `tab` to move between links.

## What changed

- Startup is *three times* faster
- New `--watch` flag
  - Works with folders too
- ~~Legacy config~~ removed

| Platform | Startup | Status |
|---|---:|:---:|
| macOS | 41 ms | ready |
| Linux | 38 ms | ready |
| Windows | 67 ms | testing |

## Checklist

- [x] Freeze the branch
- [x] Update the changelog
- [ ] Publish the release notes

```sh
aurora build --release
aurora publish --channel stable
```

1. Ship to 10% of users
2. Watch the error rate for an hour
3. Ship to everyone
