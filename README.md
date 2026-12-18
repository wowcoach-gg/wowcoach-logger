# WowCoach Logger

A World of Warcraft addon that turns your combat log on when you enter a dungeon or raid and off a couple of minutes after you leave, so every run can be coached at [WowCoach](https://forever.wowcoach.gg). Type `/wowcoach` in game for options.

What players see on CurseForge is in [CURSEFORGE.md](CURSEFORGE.md). Changes are in [CHANGELOG.md](CHANGELOG.md).

## What it does in the game

It calls `LoggingCombat`, may set the `advancedCombatLogging` setting (players can turn that off), reads `GetInstanceInfo` and `UnitIsDeadOrGhost`, and counts `ENCOUNTER_END` and `PLAYER_DEAD` for the end-of-run recap. `Bindings.xml` adds one key binding. It never reads the log, has no network access, and stores only its own settings (`WowCoachLoggerDB`) and per-character state (`WowCoachLoggerCharDB`).

## Development

- Tests: `lua5.1 tests/logger_test.lua ./` runs the logic against a fake WoW API. CI runs them on pushes to main and on pull requests.
- Release: add a CHANGELOG entry, then push a tag such as `v1.0.1` on main. The packager writes the tag into the TOC (`@project-version@`). The release workflow runs the tests and builds the zip with the [BigWigs packager](https://github.com/BigWigsMods/packager).
- Each game patch: check `## Interface:` against `/dump select(4, GetBuildInfo())` in game.

## Reporting a problem

Open an issue with your game version, what you expected and what happened. `/wowcoach status` output helps.

## License

MIT. See [LICENSE](LICENSE).
