<p align="center">
  <img src="docs/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">HemaTado</h1>
<p align="center">
  Check the temperature, turn up the heat and get back to work.<br>
  A tiny Mac app for <strong>tado° V3 and V3+</strong> heating.
</p>
<p align="center">
  Apple silicon · macOS 15 or later · Under 1 MB
</p>
<p align="center">
  <a href="https://github.com/JovanVeljanoski/HemaTado/releases/download/v0.3.5/HemaTado-0.3.5-arm64.zip"><strong>Download HemaTado 0.3.5 for Mac</strong></a> · <a href="https://github.com/JovanVeljanoski/HemaTado/releases/tag/v0.3.5">Release notes</a>
  <br><sub>323 KB ZIP · This build is not notarized by Apple.</sub>
</p>

<p align="center">
  <img src="docs/living-room.png" width="420" alt="Living room at 21.4 °C and 48% humidity, a 21.5 °C target, and a chart of the day's heating activity">
  <br><sub>HemaTado in preview mode with sample readings.</sub>
</p>

## Why HemaTado?

You’re at your desk and the room feels cold. Is the heating on? Would half a degree help? You should be able to check and make a change without reaching for your phone.

Close the window with the red button or **⌘W**. HemaTado stays in the Dock, ready to reopen with a click. There’s no menu bar icon, minimized window or login item. Press **⌘Q** to quit completely. Your thermostat keeps the setting you chose.

## Get started

1. [Download the ZIP](https://github.com/JovanVeljanoski/HemaTado/releases/download/v0.3.5/HemaTado-0.3.5-arm64.zip), unzip it and move **HemaTado.app** to Applications. The app is ad hoc signed and unnotarized, so macOS may block it on first launch. You can also [build it from source](BUILDING.md).
2. Open **HemaTado** and choose **Connect to tado°**. Check that the codes match, then approve the connection in your browser.
3. Click the room name to switch rooms. Use **−** or **+** to adjust the target by 0.5 °C.

HemaTado uses the first home on your account and displays Celsius. **tado° X and Intel Macs are unsupported.**

## Reading the room

- **Is the heating on?** Green means the room is asking for heat. **Idle** means heating is enabled but the room doesn’t need it right now. The light reflects the last room reading, so it can’t tell you whether the boiler is running.
- **Want it warmer later?** Switch the room off, set the next target and switch it back on when you’re ready. **Resume schedule** hands control back to tado°.
- **What happened overnight?** Browse days with the arrows. Hover over the graph to see the nearest recorded room reading, its time and units. Click the labels to show or hide **Inside temperature**, **Humidity**, **Heating** and **Outside temperature**. HemaTado remembers your choices. Darker bands mean stronger heating demand.
- **How cold was it outside?** Outside temperature starts off. Turn it on to see the weather in your tado° daily report on the same scale as your room. Some days have only a few readings or none at all. Older cached days may need a fresh report.
- **Want a heads-up?** Press **⌘,** to set high or low temperature and humidity alerts for all rooms. Alerts are off by default. Allow notifications when prompted. On the first reading at or beyond a limit, HemaTado sends a notification. The Dock badge counts affected rooms, even with the window closed. Each alert resets once the reading is back inside its limit by 0.3 °C or 2 humidity percentage points.

## At home and away

HemaTado uses your paired bridge whenever it’s available. It switches to **Cloud** when you leave home and reconnects automatically when the bridge is back in reach.

| Connection | Automatic room checks | How long changes last |
| --- | --- | --- |
| **Local** · Home Wi-Fi | About once a minute with the window visible, or every five minutes for background alerts | Your bridge sets the duration of manual changes. |
| **Cloud** · Anywhere with internet | Every 30 minutes or longer, depending on your daily allowance | Temperature changes last until the next schedule block. Switching a room on or off lasts until you change it or resume the schedule. |

**Which sensor am I seeing?** Hover over the temperature or humidity in Local mode to compare devices. HemaTado prefers a single wall thermostat or wireless temperature sensor. Otherwise it uses the first matching thermostat in the saved room order.

**Why does Humidity say Cloud?** If the bridge repeats a humidity reading and today’s graph differs by at least one percentage point, HemaTado uses the graph’s latest reading for that room and its alerts. It also fills in missing humidity. The time beside **Humidity** shows when the cloud sample was recorded. A change at the bridge takes priority again. Temperature and heating controls stay local.

**How fresh is the reading?** The time shows the last bridge check. Press **⌘R** to check again. The sensor may still report the same measurement.

**Daily graphs** and **Resume schedule** always use Cloud. Graphs refresh about once an hour while visible. Humidity reuses those readings for up to 75 minutes or until midnight, whichever comes first. It makes no extra requests, including when the window is closed.

**Background checks** run only with alerts enabled. Alerts can miss brief changes between checks. They pause when your Mac sleeps or you quit HemaTado.

To use Local, choose **Settings → Pair bridge** and enter the eight-digit HomeKit code printed on the bridge. This takes its HomeKit pairing slot. If Apple Home or another controller already uses it, stay on Cloud. Before removing HemaTado, unpair it in Settings while at home. If your bridge is permanently unavailable, you can forget it when signing out. This deletes the key on your Mac and leaves the bridge paired, so using it again may require a HomeKit reset.

<details>
<summary>Why are cloud readings less frequent?</summary>

tado° [limits daily API requests](https://support.tado.com/en/articles/12165739-limitation-for-rest-api-usage). HemaTado fetches all rooms together, caches graphs and slows automatic checks as the allowance runs low. Press **⌘R** to refresh. Local readings and temperature changes don’t use that allowance.

</details>

<details>
<summary>What stays on my Mac?</summary>

HemaTado keeps the cloud session in macOS Keychain and the local pairing in a separate encrypted file tied to this Mac. It never saves the sticker code. Room preferences and cached charts stay on your Mac. HemaTado saves only inside and outside temperature, humidity, heating demand and target intervals for the charts. Existing charts are converted on your Mac to a smaller, numeric format. Signing out clears cached charts and HemaTado notifications. There’s no analytics service or HemaTado server.

</details>

## Why the name?

*Hema* means blood. [Blood](https://blood-lang.org/) is also the programming language behind HemaTado’s [climate engine](engine/main.blood). It handles small decisions like rounding to the next half degree and keeping alerts from repeating when the temperature hovers near a limit.

Swift and AppKit draw the window. The Blood code compiles into the app, so there’s no separate runtime to install.

[MIT license](LICENSE) · [Build from source](BUILDING.md) · [Report an issue](https://github.com/JovanVeljanoski/HemaTado/issues)

HemaTado is an independent project, unaffiliated with tado°.
