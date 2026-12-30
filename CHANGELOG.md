# Changelog

## Unreleased

- The addon is now called WowCoach (it was WowCoach Logger), because it does more than record. Its folder is `WowCoach`: if you had a test version, delete the old `WowCoachLogger` folder, or both will record. Commands stay the same.
- Raid plans, for WoW Forever: copy a plan from the website, type `/wowcoach plan` and paste it. Every job gets somebody whose class can do it, you change any name you like, and one button shows each raider with the addon their own job and place.
- The plan lies on the game's own picture of the boss room. Click through the moments of the fight: the map shows who goes where, and the list shows who has a job then.
- Edit the plan in the game: drag groups, draw arrows, lines, circles, words and raid signs on the map of each moment, drag them where you want them, and change moments, notes, jobs and groups. Undo takes changes back, and Start over returns to the plan you pasted.
- Copy the plan: one line with all your changes and drawings, without anybody's name.
- A raider's card steps through the moments of the fight. A small map with your place and your jobs can stay on screen during the boss fight. It is off until you switch it on.
- Somebody who misses part of a plan, joins later or reloads gets it by itself. A fight in the middle of sending only pauses it, and the window says so if the game shows no sign that the plan arrived.
- The plan window shows whether the combat log is recording, with a button to the logging settings. They open in a window of our own, so the button also works with the game's controller interface.
- Controller support in all WowCoach windows: the D-pad moves, A selects, B goes back, LB and RB step through the fight, Y edits. On the map, hold A and move the stick to draw. Your other buttons and your key bindings stay as they are.
- New key binding: open the raid plan or your job.
- Every plan you open is kept, one per boss. Next week it is one click.
- A group or one person stands elsewhere at one moment? Their card says where to go, with a number on their map. The leader clicks through those moments.
- Somebody leaves: one seat changes, the window says who takes what, and only the people whose job changed see their card again.
- If the leader and an assistant both send a plan, everybody ends up with the same one, and the window says whose.
- For people without the addon, a second button posts the jobs in raid chat.
- Click the minimap button for the raid plan, or your own job if your leader sent one. Shift-click starts or stops recording (that was a plain click before), and a right-click still opens the options. The entry in the game's AddOns menu opens the plan too. On Retail a click still starts or stops recording.
- `/wowcoach myjob` shows your job again. When a fight starts, everything closes but the small map, if you switched that on.

## 1.0.0-rc3

- Split settings into Recording, Instance Rules and Display with a persistent status header.
- Improve contrast, simplify idle text and hide empty search and paging controls.
- Dim unavailable countdown and timer options while preserving saved preferences.
- Show how to restore the minimap icon when OneForAll collects it.

## 1.0.0-rc2

- Target Retail 12.1.7 and Forever 1.60.1 in one package.
- Search visited instances and set rules per difficulty. Common Retail filters are available before the first visit when the client supplies them.
- Add ready-check reminders, an optional keep-recording prompt, `/wowcoach keep` and optional LibDataBroker support.
- Preserve the active run if a stop is refused and retry an automatic stop once.

## 1.0.0-rc1

- See the stop countdown in settings, the minimap tooltip, the recording badge and `/wowcoach status`.
- Updated the settings page and added the WowCoach icon.

- Records a combat log in dungeons and raids, and stops after you leave.
- Choose where: dungeons, raids, battlegrounds, arenas, scenarios, open world.
- Choose how: automatically, ask me each time, or never.
- Choose when it stops: after you leave (right away, or 1, 2 or 5 minutes later), or never.
- Keeps recording while you're dead or running back from the graveyard.
- A log you start with /combatlog is yours. Stop one and it stays off in that instance, through wipes and reloads, and it tells you why if you come back. A fresh run later records again.
- Turns on Advanced Combat Logging before it starts a log, or just reminds you.
- One chat line when a run ends: time inside, boss kills, wipes, your deaths. Shown even with other chat messages off.
- The minimap icon has a status light. It is red while recording, grey when there's nothing to record, amber when this place should be recorded but isn't. Click to start or stop, right-click for options, drag to move, or hide it.
- An optional larger REC badge with the time recorded (off by default). Move or lock it.
- Works alongside other addons that control combat logging: if one turns the log off during your run, it's turned back on once, and chat names the addon. If it happens again it's left off, so two addons never fight.
- Tells you once when a log has run over an hour outside the places you chose.
- Works with the controller interface: it uses chat instead of popups there, which the game blocks for addons.
- A key binding to start and stop recording; `/wowcoach`, `/wowcoach status` and `/wowcoach help`.
- Remembered answers are per character.
- If something goes wrong in a game version it doesn't expect, it says so once and tells you where to report it.
