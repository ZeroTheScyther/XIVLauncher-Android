# Contributing

This launcher does one thing: run FFXIV on Android phones. Changes are judged against that.

## Before you start

Open an issue before any large change. Describe what it does and why.
Wait for a yes before you build it. Unplanned large PRs may be closed.

Small fixes can go straight to a PR.

## What gets merged

- Fixes for bugs players actually hit.
- Changes that help most players on supported phones.
- Performance changes with before and after numbers from a real device: FPS, temperature, load time.

## What does not

- Options most phones can't run well.
- Support for other games or general Windows apps.
- Features only the author can maintain.
- Closed-source binaries or libraries.
- Anything that touches login, accounts or credentials without a prior issue.

If you want to try a different driver, DXVK or FEX build, use the import options in Settings. They exist so experiments don't need code changes.

## Pull requests

- One change per PR.
- Say what you tested and on which phone and chip.
- Say what you did not test.
- Keep commit messages to one line.
