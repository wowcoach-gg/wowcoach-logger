# WowCoach

A World of Warcraft addon. On Retail and Forever it turns your combat log on when you enter a dungeon or raid and off a couple of minutes after you leave. On Forever it also shows raid plans: who does what, and where, on the map of the boss room. Type `/wowcoach` in game for options.

What players see on CurseForge is in [store/CURSEFORGE.md](store/CURSEFORGE.md). Changes are in [CHANGELOG.md](CHANGELOG.md).

## What it does in the game

It calls `LoggingCombat`, may set the `advancedCombatLogging` setting (players can turn that off), reads `GetInstanceInfo` and `UnitIsDeadOrGhost`, and counts `ENCOUNTER_END` and `PLAYER_DEAD` for the end-of-run recap. `Bindings.xml` adds two key bindings. The button at the minimap shows whether it records. It can be dragged along the edge or switched off in the options. The addon never reads the log, has no network access, and stores only its own settings (`WowCoachDB`), per-character state (`WowCoachCharDB`) and the raid plans you opened, one per boss, with their names (`WowCoachPlanDB`).

### Raid plans (WoW Forever only)

`/wowcoach plan`, or a click on the WowCoach button at the minimap, opens a plan made on the website, pasted as one line of text. A raider whose leader sent a plan gets their own job from the same click. `Plan.lua` reads and checks it, `PlanEditor.lua` lets the leader change it and draw on the map, always on the plan's own text, `Pad.lua` steers our windows with a controller without touching key bindings, and `PlanWindow.lua` draws it, on the game's own map files that `PlanMaps.lua` names by number for each boss. A plan names seats (Tank 1, Healer 1); the addon fills them from the raid group and the leader can change any name. A plan can also send a group, or one person, to another place at one moment: the raider's map numbers those places, and the leader can step through them. A leader or assistant can show everybody with the addon their job. That uses addon messages inside the group, never while the player is in a fight. A plan goes out only after the button is pressed; a fight on the way pauses it. By itself, each raider's addon answers that the plan arrived, asks for pieces that got lost, and asks for the plan after joining the group or a reload. The addon of whoever sent the plan then repeats it for the whole group. Everybody with the addon gets the whole plan with all names; their card shows their own part. A repeat has limits, so a piece can stay lost: the leader sees how many have the plan. The game's "sent" isn't taken as proof: the leader's addon checks that its own messages came back. Every value in a received plan is checked, and only the leader or an assistant can send one. If several of them send, the later plan counts for everybody, in the same second the raid leader's; a plan that breaks off on the way counts for nobody. Nothing in a plan is ever run as code, and colour codes, links and pictures are taken out. A job that fits nobody stays in the list as an open job, and the leader is asked before sending. If a window or the map can't be drawn, the same words come in the raider's own chat window. `/wowcoach plancheck` tries every game call this needs and says which ones work; run it first after a big game update.

## Development

- Tests: `lua5.1 tests/logger_test.lua ./` runs the logic against a fake WoW API. CI runs them on pushes to main and on pull requests.
- Release: add a CHANGELOG entry, then push a tag such as `v1.0.1` on main. The packager writes the tag into the TOC (`@project-version@`). The release workflow runs the tests and builds the zip with the [BigWigs packager](https://github.com/BigWigsMods/packager).
- Each game patch: check both clients separately and verify `## Interface:` against `/dump select(4, GetBuildInfo())` in game.

## Reporting a problem

Open an issue with your game version, what you expected and what happened. `/wowcoach status` output helps.

## License

MIT. See [LICENSE](LICENSE).
