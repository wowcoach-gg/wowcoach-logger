**Automatic combat logging for WoW Retail and WoW Forever, and raid plans for WoW Forever.**

Enter a dungeon or raid and recording starts. Leave and a **two-minute countdown** begins. Step back inside before it ends to keep the same log. You can release and run back to your body without splitting the recording.

WoW writes the files to your local `Logs` folder. This addon never reads or uploads them. Logging needs no account or companion app.

## Raid plans on WoW Forever

Copy a plan from [forever.wowcoach.gg](https://forever.wowcoach.gg), type `/wowcoach plan` and paste it. You see the boss room with everybody's place, step by step through the fight, and a name for every job. Change anything in the game: drag groups, draw on the map, rewrite jobs and notes. One button shows each raider with the addon their own job and place. For everybody else, post the jobs in raid chat.

## See what’s recording

Hover over the minimap icon to see the timer. On WoW Forever, click for the raid plan or your own job and Shift-click to start or stop recording. On Retail, click to start or stop recording. Right-click for settings, or drag the icon to move it.

- **Red** means recording. After you leave, the tooltip shows how much time is left.
- **Amber** means you’re in a zone you selected for recording, but the log is off. Shift-click the icon to start recording, on either version.
- **Grey** means idle.

Prefer a timer on screen? Turn on the recording badge. You can hide the minimap icon and bind a key to toggle recording.

## Where did my minimap icon go?

Check **Display** in WowCoach and make sure the minimap icon is enabled. Some addons move icons into a button bar.

**OneForAll** users can left-click the OneForAll icon, hold **Shift + Alt**, and drag the WowCoach icon outside the bar. OneForAll remembers that choice. To put it back in the bar, open **Quality of Life → Kept on the minimap** in OneForAll.

## Choose what gets logged

Type `/wowcoach` or open **Options → AddOns → WowCoach**. The raid plan window has a **Logging settings** button too. All WowCoach windows work with a controller: start with the D-pad.

Use **Recording** for the defaults, **Instance Rules** for exceptions, and **Display** for messages, the minimap icon and the on-screen timer.

- **Locations** · Dungeons and raids are on by default. Add battlegrounds, arenas, scenarios or the open world.
- **Start** · Record automatically, ask on entry or use manual controls.
- **Stop** · Stop immediately, wait 1, 2 or 5 minutes, or keep recording until you stop it.
- **Detail** · Advanced Combat Logging turns on by default for health and position data. Choose a reminder instead or leave the game setting alone.
- **Recap** · See time inside, reported boss kills and wipes, and your deaths in one chat line after runs of at least a minute. You can turn off other chat messages separately.

## Only want Mythic+ or a specific raid?

On Retail, leave recording mode on **Automatic**, uncheck Dungeons and Raids, then search for **Keystone** on the **Instance Rules** tab. Set the matching dungeon difficulty to **Auto**. The rule applies when the game reports that difficulty.

On both clients, visiting an instance adds it to the search list. Choose **Auto**, **Ask** or **Off** for that instance or a particular difficulty. **Default** removes the override. A specific instance and difficulty wins over the instance, then the shared difficulty. **Manual only** pauses all automatic starts.

## Before the pull and after the run

- Get a ready-check reminder if recording is unexpectedly off. Deliberate stops and declined prompts stay quiet.
- Turn on the optional exit prompt or type `/wowcoach keep` during the countdown to keep this log going until you stop it yourself.
- If your UI provides LibDataBroker, you can use its display to see recording status and toggle logging.

## Raid plans on WoW Forever

Copy a plan from the website, click the minimap button or type `/wowcoach plan`, and paste it. The addon doesn't read your log or touch your other addons. It only sends messages for raid plans, and only to the people in your group. A plan goes out when a raid leader or assistant presses the button that shows everyone their job. By itself, the addon answers that a plan arrived, asks for parts that got lost, and asks once or twice whether there is a plan after you join a group or log in. It sends nothing while you are in a fight, and nothing to anywhere else.

## Quick commands

- `/wowcoach status` shows the current state, countdown and settings.
- `/wowcoach start` and `/wowcoach stop` control recording.
- `/wowcoach plan` opens the raid plan, `/wowcoach myjob` shows your own job (WoW Forever).
- `/wowcoach help` lists the commands.

## Why is my log still running?

Check `/wowcoach status` first. The two-minute timer starts when you leave, even if you finished the last boss earlier. Returning to a selected location cancels the countdown.

If you or another addon started logging before you entered, WowCoach leaves that log under your control. Use one automatic logger at a time. If you need to stop immediately, use `/wowcoach stop`.

## Source code and support

WowCoach is open source under the MIT license. [View the source on GitHub](https://github.com/wowcoach-gg/wowcoach-logger).

[Report a bug](https://github.com/wowcoach-gg/wowcoach-logger/issues) and include your game version, the instance, what happened and what `/wowcoach status` showed. Please leave out character names and raw combat logs.
