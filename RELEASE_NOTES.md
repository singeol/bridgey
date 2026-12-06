# Bridgey v0.7.0-alpha.1 — Keynote remote

Use a paired Android phone to start a Keynote slideshow on your Mac, advance
through builds or slides, go back, and end the show.

1. Open a presentation in Keynote and connect the two Bridgey clients.
2. On the Mac, turn on **Settings → Features → Keynote remote**. Open the
   Bridgey menu for the connected phone, choose **Allow Keynote remote for
   this connection**, and approve the macOS Automation prompt.
3. On Android, use the **Keynote remote** controls. **Next slide** advances
   the next build when the slide contains animations.
4. To revoke access, click **Keynote** in the Mac menu bar and choose
   **Stop Keynote remote**. The slideshow can continue on the Mac.
   Disconnecting also revokes access, including for previously paired phones.

## Testing the alpha

Use build 26 on both devices. Verify all four controls on an open deck, then
stop the remote on the Mac during playback. The controls should disappear on
Android. Reconnect and confirm that they return only after a new local grant.
Also try denying Automation access and opening Bridgey with Keynote closed.

The remote targets the running Keynote application. A delivery confirmation
means macOS sent the command. The presentation determines what happens at
the first or last slide. Touchpad, keyboard and laser pointer support remain
on the 0.7 roadmap.

## USB tethering prototype

The source tree includes a developer tool for the Samsung USB tethering
profile `04e8:6864`. On a connected phone, the tool exchanged Ethernet frames
over RNDIS and received a DHCP offer. System-wide internet sharing on macOS
is still in development. [USB test results and driver plan](https://github.com/singeol/bridgey/blob/v0.7.0-alpha.1/docs/usb-tethering.md).

Built with the assistance of [OpenAI Codex](https://openai.com/codex/).
