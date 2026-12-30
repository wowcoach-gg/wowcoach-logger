<!-- Everything under the line goes into the description on CurseForge. The rest of the form:
Name: WowCoach
Summary: Raid plans on the boss map for WoW Forever, and combat logging that starts and stops by itself.
Logo: store/logo-400.png
Main category: Boss Encounters. Additional: Combat, Raid & Party tools if offered.
License: MIT
Source: https://github.com/wowcoach-gg/wowcoach-logger
Issues: https://github.com/wowcoach-gg/wowcoach-logger/issues
CurseForge wants links to our own site at the bottom of the page. -->

---

WowCoach does two jobs for your raid:

- **Raid plans** (WoW Forever): the boss room with everybody's place, step by step, and a name for every job.
- **Combat logging** (WoW Forever and Retail): recording starts when you enter a dungeon or raid and stops after you leave.

## Raid plans on WoW Forever

Copy a plan from the WowCoach website, type `/wowcoach plan` and paste it. The addon puts your raid's names on the jobs, by class and role. Then make it yours:

- Change who does what, drag groups, and draw arrows, lines, circles and raid signs on the map.
- Rewrite jobs and notes for each phase. Undo takes any change back.
- Press one button and each raider with the addon sees their own job and place.
- Post the jobs in raid chat for everybody else.
- Copy the finished plan as one line of text to keep or pass on.

The last plans you opened are kept, one per boss, ready for next week. A small map with your own place can stay on screen during the fight. It's off until you switch it on.

**What it sends:** messages about raid plans, only to your group, and never while you're in a fight. A plan goes out when a raid leader or assistant presses the button. By itself, the addon confirms that a plan arrived, asks for parts that got lost, and asks for the plan after you join a group or log in. The addon of whoever sent it then sends it again. Everybody in the group with the addon gets the whole plan with all names on it; the card shows each raider their own part and the notes for the raid.

## Automatic combat logging

Enter a dungeon or raid and recording starts. Leave and a **two-minute countdown** begins. Step back inside before it ends to keep the same log. You can release and run back to your body without splitting the recording.

WoW writes the files to your local `Logs` folder. This addon never reads or uploads them. Logging needs no account or companion app.

### See what's recording

Hover over the minimap icon to see the timer.

- **Red** means recording. After you leave, the tooltip shows how much time is left.
- **Amber** means you're in a zone you selected for recording, but the log is off. Shift-click to start it.
- **Grey** means idle.

On WoW Forever, click the icon for the raid plan or your own job, and Shift-click to start or stop recording. On Retail, a plain click starts or stops recording. Right-click for settings, or drag the icon to move it.

Prefer a timer on screen? Turn on the recording badge. You can hide the minimap icon and bind a key instead.

### Choose what gets logged

Type `/wowcoach` for the settings.

- **Locations** · Dungeons and raids are on by default. Add battlegrounds, arenas, scenarios or the open world.
- **Start** · Record automatically, ask on entry or use manual controls.
- **Stop** · Stop immediately, wait 1, 2 or 5 minutes, or keep recording until you stop it.
- **Detail** · Advanced Combat Logging turns on by default for health and position data. Choose a reminder instead or leave the game setting alone.
- **Recap** · See time inside, reported boss kills and wipes, and your deaths in one chat line after runs of at least a minute.

You also get a ready-check reminder if recording is unexpectedly off. If your UI provides LibDataBroker, you can use its display to see the recording status and switch it.

### Only want Mythic+ or a specific raid?

On Retail, leave recording mode on **Automatic**, uncheck Dungeons and Raids, then search for **Keystone** on the **Instance Rules** tab. Set the matching dungeon difficulty to **Auto**.

In both games, visiting an instance adds it to the search list. Choose **Auto**, **Ask** or **Off** for that instance or a particular difficulty. **Default** removes the rule.

## Controller

All WowCoach windows work with a controller. Start with the D-pad. Your key bindings stay as they are.

## Commands

- `/wowcoach` opens the settings, `/wowcoach help` lists the commands.
- `/wowcoach plan` opens the raid plan, `/wowcoach myjob` shows your own job (WoW Forever).
- `/wowcoach start` and `/wowcoach stop` control recording.
- `/wowcoach keep` cancels the countdown.
- `/wowcoach status` shows the current state, countdown and settings.

## Common questions

**Why is my log still running?** Check `/wowcoach status`. The two-minute timer starts when you leave, even if the last boss died earlier. If you or another addon started the log, WowCoach leaves it to you. Use one automatic logger at a time.

**Where did my minimap icon go?** Check **Display** in the settings. Some addons move icons into a button bar. In **OneForAll**, left-click its icon, hold **Shift + Alt**, and drag the WowCoach icon out of the bar.

## Links

- [WowCoach for WoW Forever](https://forever.wowcoach.gg), where the raid plans are made
- [Source code on GitHub](https://github.com/wowcoach-gg/wowcoach-logger), MIT license
- [Report a bug](https://github.com/wowcoach-gg/wowcoach-logger/issues). Include your game version, the instance, what happened and what `/wowcoach status` showed. Please leave out character names and raw combat logs.
